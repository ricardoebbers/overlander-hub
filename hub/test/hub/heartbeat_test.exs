defmodule Hub.HeartbeatTest do
  use Hub.PipelineCase, async: false

  alias Hub.Queue

  setup %{tmp_dir: dir} do
    start_store(dir)
    :ok
  end

  test "enqueues a hub heartbeat with the queue depth, on its interval" do
    {:ok, _} = Queue.push(device: device(), source: "obd", type: "obd.x", data: %{})
    start_supervised!({Hub.Heartbeat, device: device(), interval_ms: 30})

    eventually(fn -> Queue.depth() >= 3 end)
    [_, first, second | _] = Queue.peek(10)

    assert %{"source" => "hub", "type" => "heartbeat", "device" => "test-hub"} = first
    assert first["data"] == %{"active_collector" => true, "queue_depth" => 1}
    assert second["data"]["queue_depth"] == 2
    assert Hub.Heartbeat.data(5) == %{"active_collector" => true, "queue_depth" => 5}
  end
end
