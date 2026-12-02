defmodule Hub do
  @moduledoc """
  In-car telemetry collector.

  Sources (`Hub.Source`) are polled by `Hub.Source.Runner`s; every reading
  becomes a contract envelope (`Hub.Message`) with a durable per-device seq
  (`Hub.Seq`) and lands in the SQLite outbox (`Hub.Queue`). `Hub.Uplink`
  drains the outbox in seq order to the server over a WebSocket
  (`Hub.Publisher.Channel`), deleting only what the server acknowledged. `Hub.Health` tracks every source; `Hub.Heartbeat` reports the
  hub itself. See `Hub.Pipeline` for the supervision tree.
  """

  @doc "Health snapshot of every source, the uplink and the hub."
  defdelegate health, to: Hub.Health, as: :snapshot

  @doc "Envelopes waiting in the outbox."
  defdelegate queue_depth, to: Hub.Queue, as: :depth
end
