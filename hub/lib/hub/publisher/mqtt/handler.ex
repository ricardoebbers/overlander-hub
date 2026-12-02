defmodule Hub.Publisher.Mqtt.Handler do
  @moduledoc false
  # Reports the MQTT connection state to Hub.Health under "mqtt".

  use Tortoise311.Handler

  require Logger

  @impl true
  def init(_opts), do: {:ok, nil}

  @impl true
  def connection(:up, state) do
    Logger.info("mqtt: connected")
    Hub.Health.report_ok("mqtt", 0)
    {:ok, state}
  end

  def connection(status, state) do
    Logger.warning("mqtt: connection #{status}")
    Hub.Health.report_error("mqtt", {:connection, status})
    {:ok, state}
  end

  @impl true
  def handle_message(_topic, _payload, state), do: {:ok, state}

  @impl true
  def subscription(_status, _topic, state), do: {:ok, state}

  @impl true
  def terminate(_reason, _state), do: :ok
end
