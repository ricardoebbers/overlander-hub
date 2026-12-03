defmodule Overlander.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        OverlanderWeb.Telemetry,
        Overlander.Repo,
        {DNSCluster, query: Application.get_env(:overlander, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Overlander.PubSub},
        # The car hubs' open channels by device, for restart requests (ADR 0023).
        {Registry, keys: :duplicate, name: Overlander.HubChannels},
        {Oban, Application.fetch_env!(:overlander, Oban)},
        Overlander.Trips.PlaceSearch,
        Overlander.Trips.RoadRoute,
        Overlander.Trips.Overpass
      ] ++
        autostart_children() ++ alert_children() ++ backup_children() ++ [OverlanderWeb.Endpoint]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Overlander.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tests drive trip state by hand; everywhere else a ticker starts trips at departure.
  defp autostart_children do
    if Application.get_env(:overlander, :trip_autostart, true),
      do: [Overlander.Trips.Autostart],
      else: []
  end

  # Tests evaluate readings by hand; everywhere else every new reading is checked.
  defp alert_children do
    if Application.get_env(:overlander, :alert_evaluator, true),
      do: [Overlander.Alerts.Evaluator],
      else: []
  end

  # Only production configures backups (config/runtime.exs).
  defp backup_children do
    if Application.get_env(:overlander, Overlander.Backup),
      do: [Overlander.Backup],
      else: []
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    OverlanderWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
