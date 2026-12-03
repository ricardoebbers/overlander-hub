defmodule Hub.Publisher.Channel do
  @moduledoc """
  Sends envelopes to the server over one WebSocket, as `"reading"` pushes on
  the Phoenix channel `"readings"` (contract: `contracts/README.md`,
  ADR 0004), with Slipstream as the client.

  * The ingest token goes in the `Sec-WebSocket-Protocol` header, the way
    Phoenix's `auth_token` expects it, so it never shows up in a URL or a
    log line. `wss://` URLs are checked against the system's CA certificates
    (Mint's default).
  * `publish_async/2` pushes and returns `{:ok, ref}`; the caller later gets
    `{{Hub.Publisher.Channel, :channel}, ref, result}`. `result` is `:ok`
    when the server stored the envelope, already had it, or refused it for
    good (a `rejected` reply: logged here, since sending it again would not
    help). Any other reply is `{:error, {:reply, reply}}`.
  * When the connection or the channel goes down, every push still waiting
    gets `{:error, :disconnected}` or `{:error, :channel_closed}` at once,
    and the client reconnects and rejoins with a backoff.
  * Pushes go out on one connection in call order.
  * A `"restart"` push from the server goes to `Hub.Restart`, and its reply
    goes back as a `"restart_reply"` push (ADR 0023). The server's answer
    to that push needs nothing from the hub.

  Options (from `config :hub, :server`): `:url`, e.g.
  `"wss://example.fly.dev/hub/websocket"`, and `:token`, the device's
  ingest token. Connection state is reported to `Hub.Health` as `"server"`.
  """

  @behaviour Hub.Publisher

  use Slipstream

  require Logger

  alias Hub.Health

  @tag {__MODULE__, :channel}
  @topic "readings"
  @event "reading"

  @impl Hub.Publisher
  def child_specs(opts), do: [{__MODULE__, opts}]

  def start_link(opts), do: Slipstream.start_link(__MODULE__, opts, name: __MODULE__)

  @impl Hub.Publisher
  def publish_async(envelope, _opts), do: GenServer.call(__MODULE__, {:push, envelope})

  @impl Slipstream
  def init(opts) do
    Health.register("server")
    socket = new_socket() |> assign(:waiting, %{})

    case Keyword.get(opts, :token) do
      nil ->
        # Collecting must go on without the uplink: readings wait in the outbox
        # and every push fails with :not_joined until the token is set.
        Logger.error("server: no ingest token (HUB_INGEST_TOKEN), not connecting")
        Health.report_error("server", :missing_ingest_token)
        {:ok, socket}

      token ->
        {:ok, connect!(socket, config(opts, token))}
    end
  end

  defp config(opts, token) do
    config = [
      uri: Keyword.fetch!(opts, :url),
      headers: [
        {"sec-websocket-protocol",
         "phoenix, base64url.bearer.phx." <> Base.encode64(token, padding: false)}
      ],
      reconnect_after_msec: [500, 1_000, 2_000, 5_000, 15_000]
    ]

    # Slipstream.SocketTest drives a client started with test_mode?: true.
    config ++ Keyword.take(opts, [:test_mode?])
  end

  @impl Slipstream
  def handle_connect(socket), do: {:ok, join(socket, @topic)}

  @impl Slipstream
  def handle_join(@topic, _response, socket) do
    Logger.info("server: connected")
    Health.report_ok("server", 0)
    # The uplink may be backing off after pushes refused while not joined.
    Hub.Uplink.drain_now()
    {:ok, socket}
  end

  @impl Slipstream
  def handle_call({:push, envelope}, {pid, _tag}, socket) do
    case push(socket, @topic, @event, envelope) do
      {:ok, push_ref} ->
        ref = make_ref()
        waiting = Map.put(socket.assigns.waiting, push_ref, {pid, ref})
        {:reply, {:ok, ref}, assign(socket, :waiting, waiting)}

      {:error, reason} ->
        {:reply, {:error, reason}, socket}
    end
  end

  @impl Slipstream
  def handle_reply(push_ref, reply, socket) do
    case Map.pop(socket.assigns.waiting, push_ref) do
      {nil, _waiting} ->
        {:ok, socket}

      {{pid, ref}, waiting} ->
        send(pid, {@tag, ref, result(reply)})
        {:ok, assign(socket, :waiting, waiting)}
    end
  end

  @impl Slipstream
  def handle_message(@topic, "restart", request, socket) do
    case Hub.Restart.run(request) do
      {:ok, reply} ->
        # Not in `waiting`: the server's answer to it is ignored like any late reply.
        _ = push(socket, @topic, "restart_reply", reply)
        {:ok, socket}

      :error ->
        {:ok, socket}
    end
  end

  def handle_message(topic, event, _message, socket) do
    Logger.debug("server: ignoring #{inspect(event)} on #{inspect(topic)}")
    {:ok, socket}
  end

  @impl Slipstream
  def handle_topic_close(topic, reason, socket) do
    Logger.warning("server: channel closed (#{inspect(reason)})")
    Health.report_error("server", {:channel_closed, reason})
    rejoin(fail_waiting(socket, :channel_closed), topic)
  end

  @impl Slipstream
  def handle_disconnect(reason, socket) do
    Logger.warning("server: disconnected (#{inspect(reason)})")
    Health.report_error("server", {:disconnected, reason})
    reconnect(fail_waiting(socket, :disconnected))
  end

  defp result(:ok), do: :ok
  defp result({:ok, _response}), do: :ok

  defp result({:error, %{"rejected" => reason}}) do
    Logger.warning("server: reading rejected for good, dropping it: #{reason}")
    :ok
  end

  defp result(other), do: {:error, {:reply, other}}

  defp fail_waiting(socket, reason) do
    for {_push_ref, {pid, ref}} <- socket.assigns.waiting,
        do: send(pid, {@tag, ref, {:error, reason}})

    assign(socket, :waiting, %{})
  end
end
