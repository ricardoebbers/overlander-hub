defmodule Overlander.Backup do
  @moduledoc """
  Daily encrypted `pg_dump` of the database to object storage (Tigris on Fly,
  ADR 0005), independent of the database host's own backups.

  Once an hour it asks the bucket whether today's (UTC) object exists and makes
  it if not, so a restart, a deploy or a failed attempt only delays the day's
  backup. The dump is encrypted with `openssl cms` for the owner's certificate
  before it leaves the machine; only the private key, kept outside Fly and
  Tigris, decrypts it. Restore: infra/README.md.

  Each attempt's outcome is kept for the health board (`status/0`, judged by
  `judge/2`), so a failure shows on `/health` and not only in the log.
  """
  use GenServer

  require Logger

  @every_ms :timer.hours(1)
  @settings [:bucket_url, :access_key_id, :secret_access_key, :region, :recipient_cert]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @typedoc """
  What the ticker knows: the newest day (UTC) whose backup it uploaded or
  found, the last attempt's error (nil once one works), and the day it
  started, which stands in for `latest` until it knows one.
  """
  @type status :: %{latest: Date.t() | nil, error: String.t() | nil, started_on: Date.t()}

  @doc "The ticker's latest `t:status/0`; nil where backups do not run (dev, test)."
  @spec status() :: status() | nil
  def status, do: :persistent_term.get(__MODULE__, nil)

  @doc """
  The health board's view of `status` on `today` (UTC):

    * `:green` - today's or yesterday's backup is there and no attempt since failed.
    * `:yellow`, `:failed` - today's attempt failed; it is retried every hour.
    * `:red`, `:overdue` - no backup for today or yesterday.
    * `:grey` - backups do not run here (`:not_configured`), or the first
      attempt since the start is still running (`:checking`).
  """
  @spec judge(status() | nil, Date.t()) :: %{
          level: :green | :yellow | :red | :grey,
          reason: :failed | :overdue | :not_configured | :checking | nil,
          latest: Date.t() | nil,
          error: String.t() | nil
        }
  def judge(nil, _today), do: %{level: :grey, reason: :not_configured, latest: nil, error: nil}

  def judge(status, today) do
    {level, reason} =
      cond do
        status.latest == today -> {:green, nil}
        Date.diff(today, status.latest || status.started_on) > 1 -> {:red, :overdue}
        status.error -> {:yellow, :failed}
        status.latest -> {:green, nil}
        true -> {:grey, :checking}
      end

    %{level: level, reason: reason, latest: status.latest, error: status.error}
  end

  @impl true
  def init(nil) do
    status = %{latest: nil, error: nil, started_on: Date.utc_today()}
    :persistent_term.put(__MODULE__, status)
    {:ok, status, {:continue, :tick}}
  end

  @impl true
  def handle_continue(:tick, status), do: tick(status)

  @impl true
  def handle_info(:tick, status), do: tick(status)

  # Failures are logged, kept for the health board and retried on the next
  # tick; crashing here would restart-loop and could stop the whole app.
  defp tick(status) do
    today = Date.utc_today()

    status =
      try do
        case ensure(Application.fetch_env!(:overlander, __MODULE__), today) do
          {:ok, key} ->
            Logger.info("database backup #{key} uploaded")
            %{status | latest: today, error: nil}

          :exists ->
            %{status | latest: today, error: nil}

          {:error, reason} ->
            failed(status, reason)
        end
      rescue
        error -> failed(status, Exception.message(error))
      catch
        # An exit (e.g. from :httpc) would otherwise crash the ticker, and a
        # restart re-runs the tick at once: enough of those stop the app.
        kind, reason -> failed(status, Exception.format_banner(kind, reason))
      end

    # Written once an hour, so the global GC a :persistent_term update costs is negligible.
    :persistent_term.put(__MODULE__, status)
    Process.send_after(self(), :tick, @every_ms)
    {:noreply, status}
  end

  defp failed(status, reason) do
    Logger.error("database backup failed: #{reason}")
    %{status | error: reason}
  end

  @doc """
  Makes the backup for `date` unless the bucket already has it: `pg_dump` of
  `Overlander.Repo`'s database, encrypted for `config[:recipient_cert]`, sent
  to `config[:bucket_url]`. Returns `{:ok, key}` once uploaded, `:exists`, or
  `{:error, reason}`.
  """
  def ensure(config, date) do
    # shortcut: objects are never deleted, revisit when the bucket's size matters (#77).
    key = "#{Date.to_iso8601(date)}.dump.cms"

    with :ok <- check(config),
         {:ok, false} <- exists?(config, key),
         :ok <- dump_and_upload(config, key) do
      {:ok, key}
    else
      {:ok, true} -> :exists
      {:error, _reason} = error -> error
    end
  end

  defp check(config) do
    case Enum.reject(@settings, &config[&1]) do
      [] -> :ok
      missing -> {:error, "settings missing: #{Enum.join(missing, ", ")} (infra/README.md)"}
    end
  end

  defp exists?(config, key) do
    case request(config, :head, key) do
      {:ok, 200, _body} -> {:ok, true}
      {:ok, 404, _body} -> {:ok, false}
      {:ok, status, _body} -> {:error, "checking #{key} answered #{status}"}
      {:error, _reason} = error -> error
    end
  end

  # The plain dump is written only to this machine's disk and removed with
  # the directory, whatever happens.
  defp dump_and_upload(config, key) do
    dir = Path.join(System.tmp_dir!(), "overlander-backup-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    [dump, cert, encrypted] = Enum.map(~w(db.dump recipient.pem db.dump.cms), &Path.join(dir, &1))

    try do
      File.write!(cert, config[:recipient_cert])

      with :ok <- cmd("pg_dump", ["--format=custom", "--file", dump], pg_env()),
           # -stream keeps memory flat whatever the dump's size; GCM makes
           # tampering fail the decryption.
           :ok <-
             cmd("openssl", [
               "cms",
               "-encrypt",
               "-binary",
               "-stream",
               "-aes-256-gcm",
               "-recip",
               cert,
               "-keyopt",
               "rsa_padding_mode:oaep",
               "-outform",
               "DER",
               "-in",
               dump,
               "-out",
               encrypted
             ]) do
        File.rm!(dump)
        put(config, key, encrypted)
      end
    after
      File.rm_rf!(dir)
    end
  end

  defp cmd(executable, args, env \\ []) do
    case System.cmd(executable, args, env: env, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> {:error, "#{executable} exited with #{status}: #{String.trim(output)}"}
    end
  end

  # libpq reads the password from the environment, so it never shows in `ps`.
  defp pg_env do
    repo = Overlander.Repo.config()

    [
      {"PGHOST", repo[:hostname]},
      {"PGPORT", to_string(repo[:port] || 5432)},
      {"PGUSER", repo[:username]},
      {"PGPASSWORD", repo[:password]},
      {"PGDATABASE", repo[:database]}
    ]
  end

  # One PUT takes up to 5 GB, the Developer plan's whole database.
  defp put(config, key, path) do
    size = File.stat!(path).size

    hash =
      path
      |> File.stream!(1_048_576)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {:ok, file} = File.open(path, [:read, :binary])

    # Streamed from disk, so the app's memory does not grow with the dump.
    body =
      {fn file ->
         case IO.binread(file, 1_048_576) do
           :eof -> :eof
           data -> {:ok, data, file}
         end
       end, file}

    try do
      case request(config, :put, key, hash, [{"content-length", to_string(size)}], body) do
        {:ok, 200, _body} -> :ok
        {:ok, status, body} -> {:error, "uploading #{key} answered #{status}: #{body}"}
        {:error, _reason} = error -> error
      end
    after
      File.close(file)
    end
  end

  @empty_sha256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  defp request(config, method, key, hash \\ @empty_sha256, headers \\ [], body \\ "") do
    url = config[:bucket_url] <> "/" <> key
    method_name = method |> Atom.to_string() |> String.upcase()
    signed = sign(method_name, url, headers, hash, config, DateTime.utc_now())
    httpc_headers = for {name, value} <- signed, do: {~c"#{name}", ~c"#{value}"}

    request =
      if method == :put,
        do: {url, httpc_headers, ~c"application/octet-stream", body},
        else: {url, httpc_headers}

    http_options = [
      timeout: :timer.minutes(30),
      connect_timeout: :timer.seconds(30),
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]

    case :httpc.request(method, request, http_options, body_format: :binary) do
      {:ok, {{_version, status, _reason}, _headers, body}} -> {:ok, status, body}
      {:error, reason} -> {:error, "#{method_name} #{key} failed: #{inspect(reason)}"}
    end
  end

  @doc false
  # AWS Signature Version 4 in the Authorization header, as S3 and Tigris
  # expect. `headers` are extra lowercase headers to sign; returns every header
  # to send, `host` included.
  def sign(method, url, headers, payload_hash, config, now) do
    uri = URI.parse(url)
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    day = binary_part(amz_date, 0, 8)
    scope = "#{day}/#{config[:region]}/s3/aws4_request"

    host =
      if uri.port == URI.default_port(uri.scheme), do: uri.host, else: "#{uri.host}:#{uri.port}"

    headers =
      Enum.sort([
        {"host", host},
        {"x-amz-content-sha256", payload_hash},
        {"x-amz-date", amz_date} | headers
      ])

    signed_headers = Enum.map_join(headers, ";", &elem(&1, 0))

    canonical_request =
      Enum.join(
        [
          method,
          URI.encode(uri.path, &(URI.char_unreserved?(&1) or &1 == ?/)),
          uri.query || "",
          Enum.map_join(headers, fn {name, value} -> "#{name}:#{String.trim(value)}\n" end),
          signed_headers,
          payload_hash
        ],
        "\n"
      )

    string_to_sign =
      Enum.join(["AWS4-HMAC-SHA256", amz_date, scope, sha256_hex(canonical_request)], "\n")

    signing_key =
      Enum.reduce(
        [day, config[:region], "s3", "aws4_request"],
        "AWS4" <> config[:secret_access_key],
        &:crypto.mac(:hmac, :sha256, &2, &1)
      )

    signature =
      :hmac |> :crypto.mac(:sha256, signing_key, string_to_sign) |> Base.encode16(case: :lower)

    authorization =
      "AWS4-HMAC-SHA256 Credential=#{config[:access_key_id]}/#{scope}, " <>
        "SignedHeaders=#{signed_headers}, Signature=#{signature}"

    [{"authorization", authorization} | headers]
  end

  defp sha256_hex(data), do: :sha256 |> :crypto.hash(data) |> Base.encode16(case: :lower)
end
