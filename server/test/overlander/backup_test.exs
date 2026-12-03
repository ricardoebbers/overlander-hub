defmodule Overlander.BackupTest do
  # Not async: the backup reads committed rows, so this test commits one
  # outside the sandbox and removes it afterwards.
  use Overlander.DataCase, async: false

  import ExUnit.CaptureLog

  alias Ecto.Adapters.SQL.Sandbox
  alias Overlander.Backup
  alias Overlander.FakeBucket
  alias Overlander.Telemetry.IngestTokens

  @moduletag :tmp_dir

  # Needs pg_dump, pg_restore, createdb, dropdb and openssl on the PATH, of the
  # test database server's major version (pg_restore cannot target an older one).
  describe "ensure/2" do
    setup %{tmp_dir: tmp_dir} do
      # A throwaway key pair; the owner's is made the same way (infra/README.md).
      {_, 0} =
        System.cmd(
          "openssl",
          ~w(req -x509 -newkey rsa:2048 -nodes -subj /CN=backup-test -days 1 -keyout key.pem -out cert.pem),
          cd: tmp_dir,
          stderr_to_stdout: true
        )

      [recipient_cert: File.read!(Path.join(tmp_dir, "cert.pem"))]
      |> fake_bucket()
      |> Map.put(:key, Path.join(tmp_dir, "key.pem"))
    end

    test "uploads an encrypted dump that restores into a fresh database, once a day", ctx do
      {:ok, _raw, _token} =
        Sandbox.unboxed_run(Repo, fn -> IngestTokens.create("Backup teste", "backup-test") end)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.delete_all(from t in "ingest_tokens", where: t.device == "backup-test")
        end)
      end)

      assert {:ok, "2030-01-02.dump.cms"} = Backup.ensure(ctx.config, ~D[2030-01-02])
      encrypted = Agent.get(ctx.objects, & &1["2030-01-02.dump.cms"])
      # Not a plain pg_dump archive, which starts with "PGDMP".
      refute String.starts_with?(encrypted, "PGDMP")

      # The restore procedure in infra/README.md, step by step.
      File.write!(Path.join(ctx.tmp_dir, "2030-01-02.dump.cms"), encrypted)

      run!(ctx.tmp_dir, "openssl", [
        "cms",
        "-decrypt",
        "-binary",
        "-inform",
        "DER",
        "-inkey",
        ctx.key,
        "-in",
        "2030-01-02.dump.cms",
        "-out",
        "2030-01-02.dump"
      ])

      fresh = "overlander_restore_test#{System.get_env("MIX_TEST_PARTITION")}"
      run!(ctx.tmp_dir, "dropdb", ["--if-exists", "--force", fresh])
      on_exit(fn -> run!(ctx.tmp_dir, "dropdb", ["--if-exists", "--force", fresh]) end)
      run!(ctx.tmp_dir, "createdb", [fresh])

      run!(ctx.tmp_dir, "pg_restore", [
        "--no-owner",
        "--no-privileges",
        "--exit-on-error",
        "--dbname",
        fresh,
        "2030-01-02.dump"
      ])

      conn = start_supervised!({Postgrex, Keyword.put(connection(), :database, fresh)})

      assert %{rows: [["Backup teste"]]} =
               Postgrex.query!(conn, "SELECT name FROM ingest_tokens WHERE device = $1", [
                 "backup-test"
               ])

      # The day's object is never overwritten.
      Agent.update(ctx.objects, &Map.put(&1, "2030-01-02.dump.cms", "earlier"))
      assert :exists = Backup.ensure(ctx.config, ~D[2030-01-02])
      assert Agent.get(ctx.objects, & &1["2030-01-02.dump.cms"]) == "earlier"
    end

    test "names the missing settings and uploads nothing", ctx do
      config = Keyword.merge(ctx.config, recipient_cert: nil, bucket_url: nil)

      assert {:error, reason} = Backup.ensure(config, ~D[2030-01-02])
      assert reason =~ "bucket_url, recipient_cert"
      assert Agent.get(ctx.objects, & &1) == %{}
    end

    test "a refused request is an error, not a skipped day", ctx do
      config = Keyword.put(ctx.config, :bucket_url, "http://localhost:1")

      assert {:error, reason} = Backup.ensure(config, ~D[2030-01-02])
      assert reason =~ "HEAD 2030-01-02.dump.cms failed"
    end
  end

  describe "the hourly ticker" do
    setup do
      on_exit(fn ->
        Application.delete_env(:overlander, Backup)
        :persistent_term.erase(Backup)
      end)

      fake_bucket(recipient_cert: "not a certificate", retention_days: 30)
    end

    test "keeps the day it found for the health board", ctx do
      today = "#{Date.utc_today()}.dump.cms"
      Agent.update(ctx.objects, &Map.put(&1, today, "made earlier"))
      Application.put_env(:overlander, Backup, ctx.config)

      _ = :sys.get_state(start_supervised!(Backup))

      assert %{latest: latest, error: nil} = Backup.status()
      assert latest == Date.utc_today()
      assert %{level: :green} = Backup.judge(Backup.status(), Date.utc_today())
    end

    @tag :capture_log
    test "keeps a failed attempt's reason for the health board", ctx do
      Application.put_env(:overlander, Backup, Keyword.put(ctx.config, :bucket_url, nil))

      _ = :sys.get_state(start_supervised!(Backup))

      assert %{latest: nil, error: error} = Backup.status()
      assert error =~ "settings missing: bucket_url"
      assert %{level: :yellow, reason: :failed} = Backup.judge(Backup.status(), Date.utc_today())
    end

    @tag :capture_log
    test "expires old backups once today's is there", ctx do
      today = Date.utc_today()
      recent = for n <- 0..6, do: backup_key(Date.add(today, -n))
      old = backup_key(Date.add(today, -400))
      put_objects(ctx.objects, [old | recent])
      Application.put_env(:overlander, Backup, ctx.config)

      _ = :sys.get_state(start_supervised!(Backup))

      assert keys(ctx.objects) == Enum.sort(recent)
    end

    # The certificate is not one, so `openssl` fails after `pg_dump`.
    @tag :capture_log
    test "deletes nothing on a day whose backup failed", ctx do
      today = Date.utc_today()
      kept = for n <- 1..20, do: backup_key(Date.add(today, -n * 30))
      put_objects(ctx.objects, kept)
      Application.put_env(:overlander, Backup, ctx.config)

      _ = :sys.get_state(start_supervised!(Backup))

      assert %{error: "openssl exited" <> _} = Backup.status()
      assert keys(ctx.objects) == Enum.sort(kept)
    end
  end

  describe "expire/2" do
    @today ~D[2030-06-30]

    setup do
      fake_bucket(retention_days: 30)
    end

    test "deletes backups older than the retention and nothing else", ctx do
      in_retention = for day <- 1..30, do: backup_key(Date.new!(2030, 6, day))

      # Not backups, however old they look.
      others = [
        "notes.txt",
        "2030-01-01.dump",
        "2030-01-01.dump.cms.part",
        "2030-01-01.DUMP.CMS",
        "x2030-01-01.dump.cms",
        "old/2030-01-01.dump.cms",
        "2030-02-30.dump.cms",
        "20300101.dump.cms"
      ]

      put_objects(
        ctx.objects,
        ["2030-05-01.dump.cms", "2030-05-30.dump.cms", "2030-05-31.dump.cms"] ++
          in_retention ++ others
      )

      assert {:ok, ["2030-05-30.dump.cms", "2030-05-01.dump.cms"]} =
               Backup.expire(ctx.config, @today)

      assert keys(ctx.objects) == Enum.sort(["2030-05-31.dump.cms" | in_retention] ++ others)
    end

    test "keeps the newest 7 however old, when backups stopped long ago", ctx do
      stopped = for day <- 1..10, do: backup_key(Date.new!(2029, 1, day))
      put_objects(ctx.objects, ["notes.txt" | stopped])

      assert {:ok, ["2029-01-03.dump.cms", "2029-01-02.dump.cms", "2029-01-01.dump.cms"]} =
               Backup.expire(ctx.config, @today)

      assert keys(ctx.objects) == Enum.sort(["notes.txt" | Enum.drop(stopped, 3)])

      # Fewer than 7 left: nothing more goes, on any later day.
      assert {:ok, []} = Backup.expire(ctx.config, Date.add(@today, 3650))
      assert length(keys(ctx.objects)) == 8
    end

    test "keeps at least 30 days whatever the setting says, and logs it", ctx do
      # Newest first: 7 recent ones, then 29 and 31 days old.
      recent = for day <- 24..30, do: backup_key(Date.new!(2030, 6, day))
      put_objects(ctx.objects, ["2030-06-01.dump.cms", "2030-05-30.dump.cms" | recent])
      config = Keyword.put(ctx.config, :retention_days, 10)

      log =
        capture_log(fn ->
          assert {:ok, ["2030-05-30.dump.cms"]} = Backup.expire(config, @today)
        end)

      assert log =~ "retention of 10 days is under the minimum, keeping 30"
      assert keys(ctx.objects) == Enum.sort(["2030-06-01.dump.cms" | recent])
    end

    test "deletes nothing without a positive whole retention", ctx do
      old = for day <- 1..10, do: backup_key(Date.new!(2029, 1, day))
      put_objects(ctx.objects, old)

      for days <- [nil, 0, -5, "30"] do
        assert {:error, reason} =
                 Backup.expire(Keyword.put(ctx.config, :retention_days, days), @today)

        assert reason =~ "BACKUP_RETENTION_DAYS"
      end

      assert keys(ctx.objects) == old
    end

    test "a refused listing is an error and deletes nothing", ctx do
      config = Keyword.put(ctx.config, :bucket_url, "http://localhost:1")

      assert {:error, reason} = Backup.expire(config, @today)
      assert reason =~ "GET ?list-type=2 failed"
    end
  end

  describe "judge/2" do
    @today ~D[2030-01-10]

    test "is grey where backups do not run, and while the first attempt runs" do
      assert %{level: :grey, reason: :not_configured} = Backup.judge(nil, @today)

      assert %{level: :grey, reason: :checking} =
               Backup.judge(%{latest: nil, error: nil, started_on: @today}, @today)
    end

    test "is green with today's or yesterday's backup and no failure since" do
      assert %{level: :green, latest: @today} =
               Backup.judge(%{latest: @today, error: nil, started_on: ~D[2030-01-01]}, @today)

      assert %{level: :green} =
               Backup.judge(%{latest: ~D[2030-01-09], error: nil, started_on: @today}, @today)
    end

    test "is yellow with the reason when today's attempt failed" do
      assert %{level: :yellow, reason: :failed, error: "bucket said 403"} =
               Backup.judge(
                 %{latest: ~D[2030-01-09], error: "bucket said 403", started_on: @today},
                 @today
               )

      assert %{level: :yellow, reason: :failed} =
               Backup.judge(%{latest: nil, error: "bucket said 403", started_on: @today}, @today)
    end

    test "is red once neither today nor yesterday has a backup" do
      assert %{level: :red, reason: :overdue, latest: ~D[2030-01-08]} =
               Backup.judge(%{latest: ~D[2030-01-08], error: nil, started_on: @today}, @today)

      # Unknown since a start two days ago: stuck or failing all along.
      assert %{level: :red, reason: :overdue} =
               Backup.judge(%{latest: nil, error: nil, started_on: ~D[2030-01-08]}, @today)
    end
  end

  # AWS's own examples for Signature Version 4 with the Authorization header:
  # https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html
  describe "sign/6" do
    @aws [
      access_key_id: "AKIAIOSFODNN7EXAMPLE",
      secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
      region: "us-east-1"
    ]
    @now ~U[2013-05-24 00:00:00Z]

    test "GET Object" do
      headers =
        Backup.sign(
          "GET",
          "https://examplebucket.s3.amazonaws.com/test.txt",
          [{"range", "bytes=0-9"}],
          "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
          @aws,
          @now
        )

      assert {"authorization",
              "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, " <>
                "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, " <>
                "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"} in headers
    end

    test "PUT Object, with a key that needs encoding" do
      payload_hash =
        :sha256 |> :crypto.hash("Welcome to Amazon S3.") |> Base.encode16(case: :lower)

      headers =
        Backup.sign(
          "PUT",
          "https://examplebucket.s3.amazonaws.com/test$file.text",
          [
            {"date", "Fri, 24 May 2013 00:00:00 GMT"},
            {"x-amz-storage-class", "REDUCED_REDUNDANCY"}
          ],
          payload_hash,
          @aws,
          @now
        )

      assert {"authorization", authorization} = List.keyfind(headers, "authorization", 0)

      assert authorization =~
               "Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd"
    end
  end

  # A fake bucket on a free port, and a config pointing at it.
  defp fake_bucket(config) do
    {:ok, objects} = start_supervised({Agent, fn -> %{} end})

    bandit =
      start_supervised!(
        {Bandit,
         plug: {FakeBucket, objects}, scheme: :http, ip: :loopback, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(bandit)

    config =
      Keyword.merge(
        [
          bucket_url: "http://localhost:#{port}",
          access_key_id: "test-key-id",
          secret_access_key: "test-secret",
          region: "auto"
        ],
        config
      )

    %{objects: objects, config: config}
  end

  defp backup_key(date), do: "#{Date.to_iso8601(date)}.dump.cms"

  defp put_objects(objects, keys) do
    new = Map.new(keys, &{&1, "made earlier"})
    Agent.update(objects, &Map.merge(&1, new))
  end

  defp keys(objects), do: objects |> Agent.get(&Map.keys/1) |> Enum.sort()

  defp connection, do: Keyword.take(Repo.config(), [:hostname, :port, :username, :password])

  defp run!(dir, executable, args) do
    conn = connection()

    env = [
      {"PGHOST", conn[:hostname]},
      {"PGPORT", to_string(conn[:port] || 5432)},
      {"PGUSER", conn[:username]},
      {"PGPASSWORD", conn[:password]}
    ]

    {output, status} = System.cmd(executable, args, cd: dir, env: env, stderr_to_stdout: true)
    assert status == 0, "#{executable} failed: #{output}"
  end
end
