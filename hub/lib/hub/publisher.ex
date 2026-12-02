defmodule Hub.Publisher do
  @moduledoc """
  Behaviour for the uplink transport.

  `publish/3` must return `:ok` only once the message is safely with the
  broker (for MQTT QoS 1: after PUBACK). `Hub.Uplink` acks the queue on
  `:ok` and retries anything else.

  `child_specs/1` lists processes the publisher needs (a connection, a
  buffer); they start before `Hub.Uplink`.
  """

  @type opts :: keyword()

  @callback child_specs(opts()) :: [Supervisor.child_spec() | {module(), term()} | module()]

  @callback publish(topic :: String.t(), payload :: binary(), opts()) :: :ok | {:error, term()}
end
