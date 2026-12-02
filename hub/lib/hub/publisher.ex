defmodule Hub.Publisher do
  @moduledoc """
  Behaviour for the uplink transport.

  `publish_async/2` hands one envelope to the transport and returns at once
  with `{:ok, ref}`. The transport later sends the calling process exactly
  one reply (see `t:reply/0`):

      {{tag, id}, ref, :ok | {:error, reason}}

  `:ok` means the server is done with the envelope: stored, already stored,
  or refused for good (sending it again would not help), so it may leave the
  outbox. A reply may never come (a lost acknowledgement, a dead
  connection): `Hub.Uplink` gives up on it after `:ack_timeout_ms`.
  `{:error, reason}` returned directly means the envelope was not handed
  over and no reply will follow.

  Several envelopes can be in flight at once. A transport must put them on
  the wire in the order `publish_async/2` was called (one WebSocket keeps
  that order); replies may arrive in any order.

  `child_specs/1` lists processes the publisher needs (a connection, a
  buffer); they start before `Hub.Uplink`.
  """

  @type opts :: keyword()

  @typedoc "The message a transport sends the caller of `publish_async/2`."
  @type reply :: {{atom(), term()}, reference(), :ok | {:error, term()}}

  @callback child_specs(opts()) :: [Supervisor.child_spec() | {module(), term()} | module()]

  @callback publish_async(envelope :: Hub.Message.t(), opts()) ::
              {:ok, reference()} | {:error, term()}
end
