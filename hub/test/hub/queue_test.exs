defmodule Hub.QueueTest do
  use Hub.PipelineCase, async: false

  alias Hub.{Message, Queue, Seq}

  setup %{tmp_dir: dir} do
    start_store(dir)
    :ok
  end

  defp push(n) do
    for i <- 1..n do
      {:ok, env} =
        Queue.push(device: device(), source: "obd", type: "obd.snapshot", data: %{"i" => i})

      env
    end
  end

  test "push stamps seq from 0 and peek returns seq order" do
    envs = push(5)
    assert Enum.map(envs, & &1["seq"]) == [0, 1, 2, 3, 4]
    assert Queue.depth() == 5
    assert Enum.map(Queue.peek(3), & &1["seq"]) == [0, 1, 2]
    assert Queue.peek(10) == envs
  end

  test "ack removes only the given seqs" do
    push(4)
    assert :ok = Queue.ack([0, 2])
    assert Enum.map(Queue.peek(10), & &1["seq"]) == [1, 3]
    assert :ok = Queue.ack([99])
    assert Queue.depth() == 2
  end

  test "an invalid reading is rejected and consumes no seq" do
    assert {:error, {:invalid, _}} =
             Queue.push(device: device(), source: "toaster", type: "x", data: %{})

    assert [%{"seq" => 0}] = push(1)
  end

  test "an envelope too large for the server's WebSocket never enters the outbox" do
    big = %{"blob" => String.duplicate("x", 60_000)}

    assert {:error, {:too_large, size}} =
             Queue.push(device: device(), source: "obd", type: "obd.snapshot", data: big)

    assert size > 60_000
    assert Queue.depth() == 0
    assert [%{"seq" => 0}] = push(1)
  end

  test "enqueue/1 takes a pre-built envelope, rejects duplicates and bumps the counter" do
    env =
      Message.new(
        source: "imu",
        device: device(),
        stream: "s0000000",
        seq: 10,
        type: "imu.summary",
        data: %{}
      )

    assert {:ok, ^env} = Queue.enqueue(env)
    assert {:error, :duplicate_seq} = Queue.enqueue(env)
    assert {:error, {:invalid, _}} = Queue.enqueue(Map.delete(env, "ts"))
    assert [%{"seq" => 11}] = push(1)
  end

  test "queue and seq survive a restart", %{tmp_dir: dir} do
    push(3)
    Queue.ack([0])
    :ok = stop_supervised(Hub.Store)
    start_supervised!({Hub.Store, data_dir: dir})

    assert Enum.map(Queue.peek(10), & &1["seq"]) == [1, 2]
    assert Seq.current(device()) == 2
    assert [%{"seq" => 3}] = push(1)
  end

  test "the stream id survives a restart and a fresh database gets a new one", %{tmp_dir: dir} do
    [%{"stream" => stream}] = push(1)
    assert stream =~ ~r/^[a-z0-9]{16}$/

    :ok = stop_supervised(Hub.Store)
    start_supervised!({Hub.Store, data_dir: dir})
    assert [%{"stream" => ^stream, "seq" => 1}] = push(1)

    :ok = stop_supervised(Hub.Store)
    start_supervised!({Hub.Store, data_dir: Path.join(dir, "fresh-install")})
    assert [%{"stream" => other, "seq" => 0}] = push(1)
    refute other == stream
  end

  test "seq is per device and monotonic" do
    assert Seq.current("other") == nil
    assert Seq.next("other") == 0
    assert Seq.next("other") == 1
    assert [%{"seq" => 0}] = push(1)
  end

  test "a new device starts past seqs still queued" do
    push(3)
    assert Seq.next("renamed") == 3
  end
end
