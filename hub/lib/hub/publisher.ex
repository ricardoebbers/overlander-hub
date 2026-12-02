defmodule Hub.Publisher do
  @moduledoc """
  Behaviour for the uplink transport.

  `publish_async/3` hands one message to the transport and returns at once
  with `{:ok, ref}`. The transport later sends the calling process exactly
  one reply (see `t:reply/0`):

      {{tag, id}, ref, :ok | {:error, reason}}

  `:ok` means the message is safely with the broker (for MQTT QoS 1: its
  PUBACK arrived). This is the shape Tortoise311 uses for its own replies,
  so `Hub.Publisher.Mqtt` passes them through untouched. A reply may never
  come (a lost PUBACK, a dead connection process): `Hub.Uplink` gives up on
  it after `:ack_timeout_ms`. `{:error, reason}` returned directly means
  the message was not handed over and no reply will follow.

  Several messages can be in flight at once. A transport must put them on
  the wire in the order `publish_async/3` was called (MQTT 3.1.1 keeps that
  order on one connection); replies may arrive in any order.

  `publish/3` is the synchronous form: it returns `:ok` only once the
  message is with the broker.

  `child_specs/1` lists processes the publisher needs (a connection, a
  buffer); they start before `Hub.Uplink`.
  """

  @type opts :: keyword()

  @typedoc "The message a transport sends the caller of `publish_async/3`."
  @type reply :: {{atom(), term()}, reference(), :ok | {:error, term()}}

  @callback child_specs(opts()) :: [Supervisor.child_spec() | {module(), term()} | module()]

  @callback publish(topic :: String.t(), payload :: binary(), opts()) :: :ok | {:error, term()}

  @callback publish_async(topic :: String.t(), payload :: binary(), opts()) ::
              {:ok, reference()} | {:error, term()}
end
