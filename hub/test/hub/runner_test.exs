defmodule Hub.Source.RunnerTest do
  use Hub.PipelineCase, async: false

  import ExUnit.CaptureLog

  alias Hub.{Health, Queue}
  alias Hub.Test.ScriptedSource

  setup %{tmp_dir: dir} do
    start_store(dir)
    start_supervised!({Hub.Source.Supervisor, device: device(), sources: []})
    :ok
  end

  defp start_source(opts) do
    {:ok, pid} =
      Supervisor.start_child(
        Hub.Source.Supervisor,
        {Hub.Source.Runner,
         {ScriptedSource, Keyword.merge([device: device(), interval_ms: 10], opts)}}
      )

    pid
  end

  test "readings are stamped and enqueued; health records them" do
    start_source(
      poll: fn n -> {:ok, [{"obd.speed", %{"kmh" => n}}], n + 1} end,
      init: fn _ -> {:ok, 0} end
    )

    eventually(fn -> Queue.depth() >= 3 end)
    [a, b, c] = Queue.peek(3)
    assert {a["seq"], b["seq"], c["seq"]} == {0, 1, 2}
    assert [a["data"]["kmh"], b["data"]["kmh"]] == [0, 1]
    assert a["source"] == "obd" and a["device"] == device() and a["type"] == "obd.speed"
    assert a["ts"] <= b["ts"]
    assert %{status: :ok, readings: r} = eventually(fn -> Health.get("obd") end)
    assert r >= 1
  end

  test "a 3-tuple overrides the source" do
    start_source(poll: fn s -> {:ok, [{"imu", "imu.summary", %{}}], s} end)
    assert [%{"source" => "imu"} | _] = eventually(fn -> Queue.peek(1) != [] && Queue.peek(1) end)
  end

  test "poll errors go to health and the runner keeps going" do
    pid = start_source(poll: fn s -> {:error, :no_adapter, s} end)

    assert %{status: :error, last_error: :no_adapter} =
             eventually(fn ->
               match?(%{errors: n} when n >= 2, Health.get("obd")) && Health.get("obd")
             end)

    assert Process.alive?(pid)
    assert Queue.depth() == 0
  end

  test "readings that break the contract are rejected and reported" do
    log =
      capture_log(fn ->
        start_source(name: "bad", poll: fn s -> {:ok, [{"Not A Type", %{}}], s} end)

        eventually(fn ->
          match?(%{status: :error, last_error: {:rejected, _}}, Health.get("bad"))
        end)
      end)

    assert log =~ "reading rejected"
    assert Queue.depth() == 0
  end

  test "an exception crashes the runner, health shows it, the supervisor restarts it" do
    {:ok, agent} = Agent.start_link(fn -> 0 end)

    capture_log(fn ->
      pid =
        start_source(
          name: "flaky",
          poll: fn s ->
            if Agent.get_and_update(agent, &{&1, &1 + 1}) == 0,
              do: raise("boom"),
              else: {:ok, [{"obd.x", %{}}], s}
          end
        )

      eventually(fn -> Queue.depth() > 0 end)
      refute Process.alive?(pid)
    end)

    assert %{status: :ok, last_error: {:exception, "boom"}, errors: 1} = Health.get("flaky")
    assert [{_, new_pid, _, _}] = Supervisor.which_children(Hub.Source.Supervisor)
    assert Process.alive?(new_pid)
  end

  test "init failures are retried without crashing" do
    {:ok, agent} = Agent.start_link(fn -> 0 end)

    start_source(
      name: "late",
      init: fn _ ->
        if Agent.get_and_update(agent, &{&1, &1 + 1}) < 2,
          do: {:error, :not_plugged_in},
          else: {:ok, nil}
      end,
      poll: fn s -> {:ok, [{"obd.x", %{}}], s} end
    )

    eventually(fn -> Queue.depth() > 0 end)

    assert %{status: :ok, errors: 2, last_error: {:init_failed, :not_plugged_in}} =
             Health.get("late")
  end
end
