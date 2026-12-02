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
        {Phoenix.PubSub, name: Overlander.PubSub}
      ] ++ mqtt_children() ++ autostart_children() ++ [OverlanderWeb.Endpoint]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Overlander.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # The MQTT subscription stays off in tests; enable it per environment in config.
  defp mqtt_children do
    if Application.get_env(:overlander, :mqtt_ingest, false),
      do: [Overlander.Telemetry.MqttIngest],
      else: []
  end

  # Tests drive trip state by hand; everywhere else a ticker starts trips at departure.
  defp autostart_children do
    if Application.get_env(:overlander, :trip_autostart, true),
      do: [Overlander.Trips.Autostart],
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
