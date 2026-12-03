defmodule Hub.RestartTest do
  @moduledoc """
  The server's restart request (ADR 0023): the shared contract corpus, then
  what a request does to the hub's own processes, with the fake sources and
  the in-memory publisher, and the round trip on the channel.
  """
  use Hub.PipelineCase, async: false
  use Slipstream.SocketTest

  import ExUnit.CaptureLog

  alias Hub.{Health, Queue, Restart}
  alias Hub.Publisher.Memory
  alias Hub.Sources.Fake
  alias Hub.Test.ScriptedSource

  @corpus Path.expand("../../../contracts/examples", __DIR__)
  @id "0b6f2c1e-5d3a-4f7b-9c8e-1a2b3c4d5e6f"

  describe "contract corpus" do
    for {dir, fun} <- [{"restart", :validate_request}, {"restart-reply", :validate_reply}],
        kind <- ~w(valid invalid),
        file <- Path.wildcard(Path.join([@corpus, dir, kind, "*.json"])) do
      @external_resource file
      @file_path file
      @kind kind
      @fun fun

      test "#{dir} #{kind}: #{Path.basename(file, ".json")}" do
        data = @file_path |> File.read!() |> Jason.decode!()

        case @kind do
          "valid" -> assert :ok = apply(Restart, @fun, [data])
          "invalid" -> assert {:error, _} = apply(Restart, @fun, [data])
        end
      end
    end

    test "is not empty" do
      for dir <- ~w(restart restart-reply) do
        assert length(Path.wildcard(Path.join([@corpus, dir, "valid", "*.json"]))) >= 3
        assert length(Path.wildcard(Path.join([@corpus, dir, "invalid", "*.json"]))) >= 6
      end
    end
  end

  describe "run/1" do
    setup %{tmp_dir: dir} do
      start_pipeline(dir,
        sources: [{Fake.Obd, seed: 3, interval_ms: 10}, {Fake.Starlink, seed: 1, interval_ms: 15}]
      )

      eventually(fn -> match?(%{status: :ok}, Health.get("obd")) end)
      :ok
    end

    test "restarts a source's runner, which reads again" do
      before = runner("obd")
      other = runner("starlink")

      log = capture_log(fn -> assert {:ok, %{"result" => "ok"}} = Restart.run(request("obd")) end)
      assert log =~ "restart obd"

      assert eventually(fn -> runner("obd") not in [nil, before] end)
      assert runner("starlink") == other
      readings = Health.get("obd").readings
      eventually(fn -> Health.get("obd").readings > readings end)
    end

    test "restarts do not use up the supervisor's crash limit, so other sources stay up" do
      supervisor = Process.whereis(Hub.Source.Supervisor)
      other = runner("starlink")

      # More than Hub.Source.Supervisor's 10 restarts in 60 s.
      capture_log(fn ->
        for _ <- 1..12, do: assert({:ok, %{"result" => "ok"}} = Restart.run(request("obd")))
      end)

      assert Process.whereis(Hub.Source.Supervisor) == supervisor
      assert runner("starlink") == other
      assert is_pid(runner("obd"))
    end

    test "answers ok with the request's id, in the reply contract" do
      {reply, _log} = with_log(fn -> Restart.run(request("starlink")) end)
      assert {:ok, %{"v" => 1, "id" => @id, "result" => "ok"} = body} = reply
      assert :ok = Restart.validate_reply(body)
    end

    test "restarts the uplink, which loses nothing from the outbox" do
      eventually(fn -> length(Memory.envelopes()) >= 10 end)
      before = Process.whereis(Hub.Uplink)

      capture_log(fn -> assert {:ok, %{"result" => "ok"}} = Restart.run(request("uplink")) end)

      assert eventually(fn -> Process.whereis(Hub.Uplink) not in [nil, before] end)
      eventually(fn -> length(Memory.envelopes()) >= 40 end)

      :ok = Supervisor.terminate_child(Hub.Pipeline, Hub.Source.Supervisor)
      :ok = Supervisor.terminate_child(Hub.Pipeline, Hub.Heartbeat)
      eventually(fn -> Queue.depth() == 0 end)

      # Resent from the lowest unacknowledged seq: maybe repeats, never a gap.
      seqs = Memory.envelopes() |> Enum.map(& &1["seq"]) |> Enum.uniq() |> Enum.sort()
      assert seqs == Enum.to_list(0..(length(seqs) - 1))
    end

    test "a name the hub does not supervise is unknown, and nothing restarts" do
      pids = [runner("obd"), runner("starlink"), Process.whereis(Hub.Uplink)]
      store = Process.whereis(Hub.Store)

      log =
        capture_log(fn ->
          # dashcam is a contract source this hub does not run; the others are
          # its own processes that are not sources.
          for name <- ~w(dashcam store health heartbeat pipeline) do
            assert {:ok, %{"result" => "unknown_source"}} = Restart.run(request(name))
          end
        end)

      assert log =~ "does not run"
      assert [runner("obd"), runner("starlink"), Process.whereis(Hub.Uplink)] == pids
      assert Process.whereis(Hub.Store) == store
    end

    test "a request that breaks the contract is refused, and nothing restarts" do
      before = runner("obd")

      for bad <- [
            request("obd") |> Map.put("command", "reboot"),
            request("obd") |> Map.put("v", 2),
            request("Elixir.Hub.Store")
          ] do
        assert {:ok, %{"id" => @id, "result" => "refused"}} = Restart.run(bad)
      end

      assert runner("obd") == before
    end

    test "a request without an id is logged and not answered" do
      log = capture_log(fn -> assert :error = Restart.run(%{"v" => 1, "target" => "obd"}) end)
      assert log =~ "not answered"
    end
  end

  test "a source stuck inside a read comes back after a restart", %{tmp_dir: dir} do
    {:ok, inits} = Agent.start_link(fn -> 0 end)

    start_pipeline(dir,
      sources: [
        {
          ScriptedSource,
          # The first instance hangs on its first read, as a stuck serial port would.
          interval_ms: 10,
          init: fn _ -> {:ok, Agent.get_and_update(inits, &{&1 + 1, &1 + 1})} end,
          poll: fn
            1 -> Process.sleep(:infinity)
            n -> {:ok, [{"obd.speed", %{"speed_kmh" => 50}}], n}
          end
        }
      ]
    )

    eventually(fn -> Agent.get(inits, & &1) == 1 end)
    Process.sleep(50)
    assert Health.get("obd").readings == 0

    capture_log(fn -> assert {:ok, %{"result" => "ok"}} = Restart.run(request("obd")) end)

    eventually(fn -> match?(%{status: :ok, readings: n} when n > 0, Health.get("obd")) end)
    assert Agent.get(inits, & &1) == 2
  end

  describe "on the channel" do
    setup do
      start_supervised!(Hub.Health)

      start_supervised!(
        {Hub.Publisher.Channel,
         url: "ws://localhost:4000/hub/websocket", token: "token-de-teste", test_mode?: true}
      )

      connect_and_assert_join Hub.Publisher.Channel, "readings", %{}, :ok
      :ok
    end

    test "a restart push gets a restart_reply push with the result" do
      capture_log(fn -> push(Hub.Publisher.Channel, "readings", "restart", request("obd")) end)

      # No source supervisor runs here, so no name matches.
      assert_push "readings", "restart_reply", %{
        "v" => 1,
        "id" => @id,
        "result" => "unknown_source"
      }
    end

    test "a malformed restart push is refused" do
      push(Hub.Publisher.Channel, "readings", "restart", Map.put(request("obd"), "v", 2))
      assert_push "readings", "restart_reply", %{"id" => @id, "result" => "refused"}
    end
  end

  defp request(target), do: %{"v" => 1, "id" => @id, "target" => target}

  defp runner(name) do
    Enum.find_value(Supervisor.which_children(Hub.Source.Supervisor), fn
      {{Hub.Source.Runner, ^name}, pid, _, _} when is_pid(pid) -> pid
      _ -> nil
    end)
  end
end
