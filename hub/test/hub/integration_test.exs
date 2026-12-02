defmodule Hub.IntegrationTest do
  @moduledoc "Fake sources -> runners -> SQLite outbox -> uplink -> Memory publisher."
  use Hub.PipelineCase, async: false

  import ExUnit.CaptureLog

  alias Hub.{Health, Message, Queue}
  alias Hub.Publisher.Memory
  alias Hub.Sources.Fake

  @sources [
    {Fake.Starlink, seed: 1, interval_ms: 15},
    {Fake.Bluetti, seed: 2, interval_ms: 25},
    {Fake.Obd, seed: 3, interval_ms: 10},
    {Fake.Imu, seed: 4, interval_ms: 10}
  ]

  defp assert_contiguous_in_order(envelopes) do
    seqs = Enum.map(envelopes, & &1["seq"])
    assert seqs == Enum.to_list(0..(length(seqs) - 1)), "seqs out of order, duplicated or missing"
  end

  # Stops everything that produces, then waits for the uplink to empty the queue.
  defp stop_sources_and_drain do
    :ok = Supervisor.terminate_child(Hub.Pipeline, Hub.Source.Supervisor)
    :ok = Supervisor.terminate_child(Hub.Pipeline, Hub.Heartbeat)
    eventually(fn -> Queue.depth() == 0 end)
  end

  defp assert_valid(messages) do
    for {topic, payload} <- messages do
      env = Jason.decode!(payload)
      assert {:ok, _} = Message.validate(env)
      assert topic == "overlander/v1/#{env["device"]}/#{env["source"]}"
    end
  end

  test "readings from every source arrive valid, in seq order, without duplicates", %{
    tmp_dir: dir
  } do
    start_pipeline(dir, sources: @sources, heartbeat_interval_ms: 50)

    eventually(fn -> length(Memory.messages()) >= 60 end)
    stop_sources_and_drain()

    assert_valid(Memory.messages())
    envelopes = Memory.envelopes()
    assert_contiguous_in_order(envelopes)

    assert envelopes |> Enum.map(& &1["source"]) |> MapSet.new() ==
             MapSet.new(~w(starlink bluetti obd imu hub))

    ts = Enum.map(envelopes, & &1["ts"])
    assert ts == Enum.sort(ts), "ts goes backwards while seq goes up"
  end

  test "a broker outage loses nothing and keeps the order", %{tmp_dir: dir} do
    start_pipeline(dir, sources: @sources)
    eventually(fn -> length(Memory.messages()) >= 10 end)

    capture_log(fn ->
      Memory.set_down(true)
      sent_before = length(Memory.messages())
      eventually(fn -> Queue.depth() >= 40 end)
      # Nothing went out while the broker was down.
      assert length(Memory.messages()) == sent_before
      assert %{status: :error, last_error: :broker_down} = Health.get("uplink")

      Memory.set_down(false)
      eventually(fn -> Queue.depth() < 5 end)
    end)

    stop_sources_and_drain()

    envelopes = Memory.envelopes()
    assert length(envelopes) >= 50
    assert_contiguous_in_order(envelopes)
    assert %{status: :ok} = Health.get("uplink")
  end

  test "queued messages survive a restart of the whole pipeline", %{tmp_dir: dir} do
    start_pipeline(dir, sources: @sources)
    Memory.set_down(true)
    capture_log(fn -> eventually(fn -> Queue.depth() >= 20 end) end)
    stop_supervised!(Hub.Pipeline)

    start_pipeline(dir, sources: [])
    eventually(fn -> Queue.depth() == 0 end)

    envelopes = Memory.envelopes()
    assert length(envelopes) >= 20
    assert_contiguous_in_order(envelopes)
  end

  test "replay runs through the same path", %{tmp_dir: dir} do
    start_pipeline(dir, sources: [{Hub.Replay, speed: 1_000.0, interval_ms: 10}])
    {:ok, events} = Hub.Replay.load(Hub.Replay.sample_path())

    eventually(fn -> length(Memory.messages()) >= length(events) + 1 end)
    assert_valid(Memory.messages())

    replayed = Enum.reject(Memory.envelopes(), &(&1["source"] == "hub"))
    assert Enum.map(replayed, & &1["data"]) == Enum.map(events, & &1.data)
    assert %{status: :ok} = Health.get("replay")
  end
end
