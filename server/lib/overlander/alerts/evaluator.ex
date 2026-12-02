defmodule Overlander.Alerts.Evaluator do
  @moduledoc """
  Checks every new reading against the alert rules (`Overlander.Alerts.evaluate/3`),
  outside the ingest path so the hub's ack never waits for it. Keeps each
  rule's minimum-duration streak in memory: a restart only delays an alert by
  up to that duration.
  """
  use GenServer

  require Logger

  alias Overlander.Alerts
  alias Overlander.Telemetry

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    Telemetry.subscribe()
    {:ok, %{}}
  end

  # A failing query (database restarting) is logged and the reading skipped;
  # crashing on every reading would restart-loop and could stop the whole app.
  @impl true
  def handle_info({:reading, reading}, streaks) do
    {:noreply, Alerts.evaluate(reading, streaks)}
  rescue
    error ->
      Logger.warning("alerts skipped a #{reading.source} reading: #{Exception.message(error)}")
      {:noreply, streaks}
  end
end
