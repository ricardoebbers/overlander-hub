defmodule Overlander.Trips.Autostart do
  @moduledoc """
  Once a minute, puts planned trips whose departure has passed in progress
  (AD-11). The "Iniciar viagem" button does the same thing earlier.
  """
  use GenServer

  require Logger

  @every_ms 60_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    every = Keyword.get(opts, :every_ms, @every_ms)
    {:ok, %{every: every}, {:continue, :tick}}
  end

  @impl true
  def handle_continue(:tick, state), do: tick(state)

  @impl true
  def handle_info(:tick, state), do: tick(state)

  # A failing query (database restarting) is logged and retried on the next
  # tick; crashing here would restart-loop and could stop the whole app.
  defp tick(state) do
    try do
      for trip <- Overlander.Trips.start_due_trips() do
        Logger.info("trip #{trip.id} started at its departure time")
      end
    rescue
      error -> Logger.warning("trip autostart skipped a tick: #{Exception.message(error)}")
    end

    Process.send_after(self(), :tick, state.every)
    {:noreply, state}
  end
end
