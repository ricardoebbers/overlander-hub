defmodule Hub.Uplink do
  @moduledoc """
  Drains `Hub.Queue` to the configured `Hub.Publisher`, lowest seq first.

  Each envelope is acked (removed from the queue) only after the publisher
  returned `:ok`, i.e. after PUBACK for MQTT. On the first failure the
  drain stops, so nothing later can overtake it, and is retried after an
  exponential backoff (`:backoff_min_ms` doubling up to `:backoff_max_ms`).
  When the queue is empty it checks again every `:idle_ms`.

  Delivery is at-least-once: a message whose PUBACK was lost is sent again,
  and the server drops the duplicate by `(device, seq)`.
  """

  use GenServer

  require Logger

  alias Hub.{Health, Message, Queue}

  @defaults [batch_size: 50, idle_ms: 1_000, backoff_min_ms: 500, backoff_max_ms: 30_000]

  @doc """
  Options: `:publisher` (module, required), `:publisher_opts`, `:batch_size`,
  `:idle_ms`, `:backoff_min_ms`, `:backoff_max_ms`.
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Asks the uplink to drain now instead of waiting for its timer."
  @spec drain_now() :: :ok
  def drain_now do
    if pid = Process.whereis(__MODULE__), do: send(pid, :drain)
    :ok
  end

  @impl true
  def init(opts) do
    opts = Keyword.merge(@defaults, opts)
    Health.register("uplink")

    state = %{
      publisher: Keyword.fetch!(opts, :publisher),
      publisher_opts: Keyword.get(opts, :publisher_opts, []),
      batch_size: opts[:batch_size],
      idle_ms: opts[:idle_ms],
      backoff_min: opts[:backoff_min_ms],
      backoff_max: opts[:backoff_max_ms],
      backoff: opts[:backoff_min_ms],
      timer: nil
    }

    {:ok, schedule(state, 0)}
  end

  @impl true
  def handle_info(:drain, state) do
    state = cancel_timer(state)

    case drain_batch(state) do
      {:ok, sent} ->
        if sent > 0, do: Health.report_ok("uplink", sent)
        next = if sent == state.batch_size, do: 0, else: state.idle_ms
        {:noreply, schedule(%{state | backoff: state.backoff_min}, next)}

      {:error, reason, sent} ->
        if sent > 0, do: Health.report_ok("uplink", sent)

        Logger.warning(
          "uplink: publish failed (#{inspect(reason)}), retry in #{state.backoff} ms"
        )

        Health.report_error("uplink", reason)
        backoff = min(state.backoff * 2, state.backoff_max)
        {:noreply, schedule(%{state | backoff: backoff}, state.backoff)}
    end
  end

  # A late reply from a Tortoise311 publish_sync that already timed out.
  def handle_info({{Tortoise311, _client}, _ref, _result}, state), do: {:noreply, state}

  def handle_info(msg, state) do
    Logger.debug("uplink: ignoring #{inspect(msg)}")
    {:noreply, state}
  end

  defp drain_batch(state) do
    state.batch_size
    |> Queue.peek()
    |> Enum.reduce_while({:ok, 0}, fn envelope, {:ok, sent} ->
      case publish(envelope, state) do
        :ok ->
          :ok = Queue.ack([envelope["seq"]])
          {:cont, {:ok, sent + 1}}

        {:error, reason} ->
          {:halt, {:error, reason, sent}}
      end
    end)
  end

  defp publish(envelope, state) do
    state.publisher.publish(
      Message.topic(envelope),
      Message.encode!(envelope),
      state.publisher_opts
    )
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp schedule(state, ms), do: %{state | timer: Process.send_after(self(), :drain, ms)}

  defp cancel_timer(%{timer: nil} = state), do: state

  defp cancel_timer(%{timer: ref} = state) do
    Process.cancel_timer(ref)
    %{state | timer: nil}
  end
end
