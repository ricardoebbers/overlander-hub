defmodule Hub.Heartbeat do
  @moduledoc """
  Enqueues the hub heartbeat every `:interval_ms` (default 30 s): source
  `hub`, type `heartbeat`, data `%{"active_collector" => true,
  "queue_depth" => depth}`. The first one goes out at start-up.
  """

  use GenServer

  alias Hub.{Health, Queue}

  @doc "Options: `:device` (required), `:interval_ms` (default 30_000)."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Builds the heartbeat data for a queue depth."
  @spec data(non_neg_integer()) :: map()
  def data(depth), do: %{"active_collector" => true, "queue_depth" => depth}

  @impl true
  def init(opts) do
    Health.register("hub")
    send(self(), :beat)

    {:ok,
     %{device: Keyword.fetch!(opts, :device), interval: Keyword.get(opts, :interval_ms, 30_000)}}
  end

  @impl true
  def handle_info(:beat, state) do
    Process.send_after(self(), :beat, state.interval)

    case Queue.push(
           device: state.device,
           source: "hub",
           type: "heartbeat",
           data: data(Queue.depth())
         ) do
      {:ok, _} -> Health.report_ok("hub", 1)
      {:error, reason} -> Health.report_error("hub", reason)
    end

    {:noreply, state}
  end
end
