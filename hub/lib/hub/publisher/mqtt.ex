defmodule Hub.Publisher.Mqtt do
  @moduledoc """
  MQTT 3.1.1 publisher on Tortoise311 (contract: `contracts/README.md`).

  * client id `hub-<device>`
  * QoS 1, retain false
  * `publish_async/3` uses `Tortoise311.publish/4`: it returns `{:ok, ref}`
    once the message is queued on the connection, and Tortoise311 later
    sends the caller `{{Tortoise311, client_id}, ref, :ok}` after the
    broker's PUBACK (or `{:error, reason}`), which is the reply
    `Hub.Publisher` asks for. Tortoise311 writes publishes to the socket in
    call order, so a window of in-flight messages keeps its order.
  * `publish/3` uses `Tortoise311.publish_sync/4`, which returns `:ok` only
    after the broker's PUBACK.

  Options (from `config :hub, :mqtt`): `:host` (default `"localhost"`),
  `:port` (default 1883), `:device` (set by `Hub.Pipeline`),
  `:publish_timeout_ms` (default 5000: how long a publish waits for the
  connection, and for `publish/3` also for the PUBACK), `:user_name`,
  `:password`.
  """

  @behaviour Hub.Publisher

  @impl true
  def child_specs(opts) do
    server =
      {Tortoise311.Transport.Tcp,
       host: opts |> Keyword.get(:host, "localhost") |> String.to_charlist(),
       port: Keyword.get(opts, :port, 1883)}

    connection =
      [
        client_id: client_id(opts),
        server: server,
        handler: {Hub.Publisher.Mqtt.Handler, []},
        user_name: Keyword.get(opts, :user_name),
        password: Keyword.get(opts, :password),
        backoff: [min_interval: 500, max_interval: 15_000]
      ]
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    [Supervisor.child_spec({Tortoise311.Connection, connection}, restart: :permanent)]
  end

  @impl true
  def publish(topic, payload, opts) when is_binary(payload) do
    Tortoise311.publish_sync(client_id(opts), topic, payload,
      qos: 1,
      retain: false,
      timeout: Keyword.get(opts, :publish_timeout_ms, 5_000)
    )
  end

  @impl true
  def publish_async(topic, payload, opts) when is_binary(payload) do
    case Tortoise311.publish(client_id(opts), topic, payload,
           qos: 1,
           retain: false,
           timeout: Keyword.get(opts, :publish_timeout_ms, 5_000)
         ) do
      {:ok, ref} when is_reference(ref) -> {:ok, ref}
      {:error, _} = error -> error
    end
  end

  @doc "MQTT client id for the configured device."
  @spec client_id(keyword()) :: String.t()
  def client_id(opts), do: "hub-" <> Keyword.fetch!(opts, :device)
end
