defmodule Hub.UplinkBenchTest do
  @moduledoc """
  Uplink throughput with a 50 ms PUBACK delay (about a Starlink round trip)
  on the Memory publisher. Excluded by default: `mix test --only bench`.
  """
  use Hub.PipelineCase, async: false

  alias Hub.Publisher.Memory
  alias Hub.{Queue, Uplink}

  @moduletag :bench
  @moduletag timeout: 120_000
  @ack_delay_ms 50

  setup %{tmp_dir: dir} do
    start_store(dir)
    start_supervised!(Memory)
    Memory.set_ack_delay(@ack_delay_ms)
    :ok
  end

  # Fills the outbox with `n` envelopes, then times the uplink draining it.
  defp drain_rate(n, max_inflight) do
    for _ <- 1..n do
      {:ok, _} = Queue.push(device: device(), source: "obd", type: "obd.snapshot", data: %{})
    end

    t0 = System.monotonic_time(:millisecond)

    start_supervised!(
      {Uplink,
       publisher: Memory,
       publisher_opts: [],
       max_inflight: max_inflight,
       ack_timeout_ms: 5_000,
       idle_ms: 10}
    )

    eventually(fn -> Queue.depth() == 0 end, 60_000, 5)
    ms = System.monotonic_time(:millisecond) - t0
    stop_supervised!(Uplink)

    seqs = Enum.map(Memory.envelopes(), & &1["seq"])
    assert seqs == Enum.sort(seqs) and length(seqs) == n
    Memory.clear()

    rate = n * 1_000 / ms
    IO.puts("max_inflight #{max_inflight}: #{n} msgs in #{ms} ms = #{Float.round(rate, 1)} msg/s")
    rate
  end

  test "a window of 32 drains far faster than one at a time" do
    IO.puts("\nPUBACK delay #{@ack_delay_ms} ms (Memory publisher)")
    one = drain_rate(100, 1)
    many = drain_rate(3_000, 32)
    IO.puts("speed-up: #{Float.round(many / one, 1)}x")
    assert many > 10 * one
  end
end
