defmodule Hub.UplinkTest do
  @moduledoc "Hub.Uplink's in-flight window against the Memory publisher's fault controls."
  use Hub.PipelineCase, async: false

  import ExUnit.CaptureLog

  alias Hub.{Health, Queue, Uplink}
  alias Hub.Publisher.Memory

  setup %{tmp_dir: dir} do
    start_store(dir)
    start_supervised!(Memory)
    :ok
  end

  defp push(n) do
    for _ <- 1..n do
      {:ok, env} = Queue.push(device: device(), source: "obd", type: "obd.snapshot", data: %{})
      env["seq"]
    end
  end

  defp start_uplink(opts) do
    opts =
      Keyword.merge(
        [
          publisher: Memory,
          publisher_opts: [],
          max_inflight: 8,
          # Longer than any test holds a PUBACK back; the lost-PUBACK test
          # sets its own.
          ack_timeout_ms: 60_000,
          idle_ms: 20,
          backoff_min_ms: 20,
          backoff_max_ms: 100
        ],
        opts
      )

    start_supervised!({Uplink, opts})
  end

  defp delivered, do: Enum.map(Memory.envelopes(), & &1["seq"])
  defp outbox, do: Enum.map(Queue.peek(1_000), & &1["seq"])

  # What the server sees: every seq in 0..n-1 at least once, and never a
  # seq more than one past the highest seen so far (no gap, ever).
  defp assert_complete_without_gaps(seqs, n) do
    assert MapSet.new(seqs) == MapSet.new(0..(n - 1)), "lost or unexpected seqs"

    Enum.reduce(seqs, -1, fn seq, max ->
      assert seq <= max + 1, "seq #{seq} arrived before #{max + 1}: #{inspect(seqs)}"
      max(seq, max)
    end)
  end

  defp duplicates(seqs) do
    seqs |> Enum.frequencies() |> Enum.filter(fn {_, n} -> n > 1 end) |> Enum.map(&elem(&1, 0))
  end

  test "max_inflight: 1 sends one at a time, waiting for each PUBACK" do
    push(5)
    Memory.hold_acks(true)
    start_uplink(max_inflight: 1)

    for seq <- 0..4 do
      eventually(fn -> Memory.held() == [seq] end)
      Process.sleep(30)
      assert delivered() == Enum.to_list(0..seq)
      Memory.release_acks([seq])
    end

    eventually(fn -> Queue.depth() == 0 end)
    assert delivered() == Enum.to_list(0..4)
  end

  test "the window fills to max_inflight and no further" do
    push(50)
    Memory.hold_acks(true)
    start_uplink(max_inflight: 8)

    eventually(fn -> Memory.held() == Enum.to_list(0..7) end)
    Process.sleep(100)
    assert delivered() == Enum.to_list(0..7)
    assert Uplink.window() == Enum.to_list(0..7)
    assert Queue.depth() == 50

    Memory.release_acks(:all)
    eventually(fn -> Memory.held() == Enum.to_list(8..15) end)
    assert Queue.depth() == 42

    Memory.hold_acks(false)
    Memory.release_acks(:all)
    eventually(fn -> Queue.depth() == 0 end)
    assert delivered() == Enum.to_list(0..49)
    assert %{status: :ok, readings: 50} = Health.get("uplink")
  end

  test "out-of-order PUBACKs never remove anything ahead of an unacked message" do
    push(20)
    Memory.hold_acks(true)
    start_uplink(max_inflight: 8)
    eventually(fn -> Memory.held() == Enum.to_list(0..7) end)

    # Acks for 7, 5, 3, 1 while 0 is outstanding: nothing leaves the
    # outbox and the window does not move.
    Memory.release_acks([7, 5, 3, 1])
    Process.sleep(50)
    assert outbox() == Enum.to_list(0..19)
    assert Uplink.window() == Enum.to_list(0..7)
    assert delivered() == Enum.to_list(0..7)

    # 0 completes the prefix 0..1; 2 is still unacked.
    Memory.release_acks([0])
    eventually(fn -> hd(outbox()) == 2 end)
    eventually(fn -> Memory.held() == [2, 4, 6, 8, 9] end)
    assert outbox() == Enum.to_list(2..19)
    assert Uplink.window() == Enum.to_list(2..9)

    Memory.release_acks([6])
    Process.sleep(30)
    assert hd(outbox()) == 2

    Memory.release_acks([2])
    eventually(fn -> hd(outbox()) == 4 end)
    Memory.release_acks([4])
    eventually(fn -> hd(outbox()) == 8 end)

    Memory.hold_acks(false)
    Memory.release_acks(:all)
    eventually(fn -> Queue.depth() == 0 end)
    assert delivered() == Enum.to_list(0..19)
  end

  test "a lost PUBACK times out and the unacked window is re-sent in order" do
    push(30)
    Memory.lose_ack(5)

    log =
      capture_log(fn ->
        start_uplink(max_inflight: 8, ack_timeout_ms: 200)
        eventually(fn -> Queue.depth() == 0 end)
      end)

    assert log =~ "ack_timeout"
    seqs = delivered()
    assert_complete_without_gaps(seqs, 30)
    # 0..4 acked; 5 lost; 6..12 acked but behind 5, so they stay and go
    # again, from 5, in order.
    assert seqs == Enum.to_list(0..12) ++ Enum.to_list(5..29)
    assert duplicates(seqs) == Enum.to_list(5..12)
    assert %{status: :ok, last_error: {:ack_timeout, 5}} = Health.get("uplink")
  end

  test "an error reply fails the window like a timeout" do
    push(10)
    Memory.hold_acks(true)
    start_uplink(max_inflight: 4)
    eventually(fn -> Memory.held() == [0, 1, 2, 3] end)
    Memory.release_acks([0])
    eventually(fn -> Memory.held() == [1, 2, 3, 4] end)

    capture_log(fn ->
      # Down fails the outstanding PUBACKs 1..4 with {:error, :broker_down}.
      Memory.set_down(true)
      eventually(fn -> match?(%{status: :error}, Health.get("uplink")) end)
      Memory.hold_acks(false)
      Memory.set_down(false)
      eventually(fn -> Queue.depth() == 0 end)
    end)

    seqs = delivered()
    assert seqs == [0, 1, 2, 3, 4] ++ Enum.to_list(1..9)
    assert_complete_without_gaps(seqs, 10)
  end

  test "a broker outage mid-window loses nothing; only unacked messages repeat" do
    push(60)
    Memory.set_ack_delay(30)
    start_uplink(max_inflight: 8)
    eventually(fn -> length(delivered()) >= 20 end)

    capture_log(fn ->
      Memory.set_down(true)
      # Everything below the outbox's head was acked before the outage
      # and must never be sent again.
      [%{"seq" => head} | _] = Queue.peek(1)
      sent_before = length(delivered())

      eventually(fn ->
        match?(%{status: :error, last_error: :broker_down}, Health.get("uplink"))
      end)

      Process.sleep(100)
      assert length(delivered()) == sent_before, "sent while the broker was down"

      Memory.set_down(false)
      eventually(fn -> Queue.depth() == 0 end)

      seqs = delivered()
      assert_complete_without_gaps(seqs, 60)
      assert Enum.all?(duplicates(seqs), &(&1 >= head))
      assert length(duplicates(seqs)) <= 8
    end)
  end

  test "a restart mid-window loses nothing", %{tmp_dir: dir} do
    push(30)
    Memory.hold_acks(true)
    start_uplink(max_inflight: 8)
    eventually(fn -> Memory.held() == Enum.to_list(0..7) end)

    # 0..2 acked; 4 acked out of order (must stay); 3, 5, 6, 7 outstanding.
    Memory.release_acks([0, 1, 2, 4])
    eventually(fn -> outbox() == Enum.to_list(3..29) end)
    eventually(fn -> length(delivered()) == 11 end)
    before = delivered()
    assert before == Enum.to_list(0..10)

    # Power cut: uplink, publisher and store go away mid-window.
    stop_supervised!(Uplink)
    stop_supervised!(Memory)
    stop_supervised!(Hub.Store)

    start_supervised!({Hub.Store, data_dir: dir})
    start_supervised!(Memory)
    start_uplink(max_inflight: 8)
    eventually(fn -> Queue.depth() == 0 end)

    after_restart = delivered()
    assert after_restart == Enum.to_list(3..29)

    seqs = before ++ after_restart
    assert_complete_without_gaps(seqs, 30)
    # Only messages that were not removed from the outbox repeat.
    assert duplicates(seqs) == Enum.to_list(3..10)
  end

  test "new messages are picked up while the window is busy" do
    push(5)
    Memory.set_ack_delay(20)
    start_uplink(max_inflight: 4)
    push(15)
    eventually(fn -> Queue.depth() == 0 end)
    assert delivered() == Enum.to_list(0..19)
  end

  test "rejects a max_inflight below 1" do
    Process.flag(:trap_exit, true)

    assert {:error, {%ArgumentError{}, _}} =
             Uplink.start_link(publisher: Memory, max_inflight: 0)
  end
end
