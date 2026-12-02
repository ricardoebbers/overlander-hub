defmodule Overlander.Telemetry.MqttIngest do
  @moduledoc """
  Keeps one MQTT subscription to `overlander/v1/+/+` and hands every message
  to `Overlander.Telemetry.ingest_mqtt/2`.

  The session is persistent (`clean_session: false`), so the broker holds
  QoS 1 messages while the server is down and delivers them on reconnect.
  """

  use Tortoise311.Handler

  require Logger

  alias Overlander.Telemetry

  @subscription_filter "overlander/v1/+/+"

  @doc "Child spec for the supervision tree, built from `:overlander, :mqtt` config."
  def child_spec(_arg) do
    settings = Application.fetch_env!(:overlander, :mqtt)

    conn_opts = [
      client_id: Keyword.fetch!(settings, :client_id),
      server:
        {Tortoise311.Transport.Tcp,
         host: Keyword.fetch!(settings, :host),
         port: Keyword.fetch!(settings, :port),
         opts: if(Keyword.get(settings, :inet6, false), do: [:inet6], else: [])},
      user_name: Keyword.get(settings, :username),
      password: Keyword.get(settings, :password),
      clean_session: false,
      handler: {__MODULE__, []},
      subscriptions: [{@subscription_filter, 1}]
    ]

    %{
      id: __MODULE__,
      start: {Tortoise311.Connection, :start_link, [conn_opts]},
      type: :worker
    }
  end

  @impl Tortoise311.Handler
  def init(_args), do: {:ok, %{}}

  @impl Tortoise311.Handler
  def connection(status, state) do
    Logger.info("mqtt ingest connection #{status}")
    {:ok, state}
  end

  @impl Tortoise311.Handler
  def subscription(status, filter, state) do
    Logger.info("mqtt ingest subscription #{filter}: #{inspect(status)}")
    {:ok, state}
  end

  @impl Tortoise311.Handler
  def handle_message(levels, payload, state) do
    case Telemetry.ingest_mqtt(levels, payload) do
      {:ok, _outcome, _reading} ->
        :ok

      {:error, reason} ->
        Logger.warning("mqtt ingest rejected #{Enum.join(levels, "/")}: #{inspect(reason)}")
    end

    {:ok, state}
  end

  @impl Tortoise311.Handler
  def terminate(_reason, _state), do: :ok
end
