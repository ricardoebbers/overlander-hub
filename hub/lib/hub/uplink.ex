defmodule Hub.Uplink do
  @moduledoc """
  Drains `Hub.Queue` to the configured `Hub.Publisher`, lowest seq first,
  with up to `:max_inflight` messages awaiting their PUBACK at once.

  ## The window

  Messages go out with `publish_async/3`, in seq order, until
  `:max_inflight` of them are unacknowledged; each PUBACK frees a slot.
  The publisher answers each one with `{{tag, id}, ref, result}`.

  Invariant: **only the contiguous acked prefix of the window leaves the
  outbox.** A PUBACK for a message whose predecessor is still unacked is
  remembered, but that message stays in the outbox (and in the window)
  until everything before it is acked. So the outbox always holds a seq
  suffix of what was sent: whatever happens next (a failure, a crash, a
  power cut), the uplink resumes from the lowest unacked seq and re-sends
  in seq order without leaving a gap, and nothing is ever deleted ahead of
  a message the broker has not confirmed. The price is that a message
  acked out of order may be re-sent after a failure (at most
  `:max_inflight` duplicates per failure); MQTT acks in order on one
  connection, so in practice this almost never happens.

  On any failure (`publish_async/3` returns an error, a reply is
  `{:error, _}`, or a PUBACK does not arrive within `:ack_timeout_ms`)
  the uplink acks the confirmed prefix, forgets the rest of the window
  (late replies for it are ignored), waits an exponential backoff
  (`:backoff_min_ms` doubling up to `:backoff_max_ms`) and re-sends from
  the lowest unacked seq. The backoff goes back to the minimum after a
  window's worth of messages (`:max_inflight`) was acked in a row, or
  when the outbox has been emptied. When nothing is queued it checks
  again every `:idle_ms`.

  PUBACKs that arrive together are acked in one SQLite transaction.

  `max_inflight: 1` is the old one-at-a-time behaviour. Delivery is
  at-least-once: anything sent but not acked may arrive again, with the
  same seq, and the server drops it by `(device, stream, seq)`.
  """

  use GenServer

  require Logger

  alias Hub.{Health, Message, Queue}

  @defaults [
    max_inflight: 32,
    ack_timeout_ms: 10_000,
    idle_ms: 1_000,
    backoff_min_ms: 500,
    backoff_max_ms: 30_000
  ]

  @doc """
  Options: `:publisher` (module, required), `:publisher_opts`,
  `:max_inflight` (default 32), `:ack_timeout_ms` (default 10 000),
  `:idle_ms`, `:backoff_min_ms`, `:backoff_max_ms`.
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Asks the uplink to drain now instead of waiting for its timer."
  @spec drain_now() :: :ok
  def drain_now do
    if pid = Process.whereis(__MODULE__), do: send(pid, :drain)
    :ok
  end

  @doc "Seqs sent and not yet removed from the outbox, in send order (for tests and iex)."
  @spec window() :: [non_neg_integer()]
  def window, do: GenServer.call(__MODULE__, :window)

  @impl true
  def init(opts) do
    opts = Keyword.merge(@defaults, opts)
    Health.register("uplink")

    max_inflight = opts[:max_inflight]

    unless is_integer(max_inflight) and max_inflight in 1..65_535 do
      raise ArgumentError, ":max_inflight must be an integer in 1..65535"
    end

    state =
      %{
        publisher: Keyword.fetch!(opts, :publisher),
        publisher_opts: Keyword.get(opts, :publisher_opts, []),
        max_inflight: max_inflight,
        ack_timeout: opts[:ack_timeout_ms],
        idle_ms: opts[:idle_ms],
        backoff_min: opts[:backoff_min_ms],
        backoff_max: opts[:backoff_max_ms],
        backoff: opts[:backoff_min_ms],
        timer: nil,
        # :running, or :backoff after a failure until the next :drain
        mode: :running,
        # seqs sent and still in the outbox, send order
        window: :queue.new(),
        # outstanding replies: ref => {seq, timeout timer}
        pending: %{},
        # seqs PUBACKed but still behind an unacked one
        acked: MapSet.new(),
        # acked prefix popped from the window, not yet deleted (newest first)
        to_ack: [],
        flush_scheduled?: false,
        # highest seq sent in the current window
        last_sent: nil,
        # messages acked since the last failure
        streak: 0
      }

    {:ok, schedule(state, 0)}
  end

  @impl true
  def handle_call(:window, _from, state), do: {:reply, :queue.to_list(state.window), state}

  @impl true
  def handle_info(:drain, state) do
    {:noreply, state |> cancel_timer() |> Map.put(:mode, :running) |> fill()}
  end

  def handle_info(:flush, state) do
    {:noreply, %{state | flush_scheduled?: false} |> flush() |> fill()}
  end

  def handle_info({:ack_timeout, ref}, state) do
    case Map.fetch(state.pending, ref) do
      {:ok, {seq, _timer}} -> {:noreply, fail(state, {:ack_timeout, seq})}
      :error -> {:noreply, state}
    end
  end

  # A publisher reply (`Hub.Publisher.reply/0`). Unknown refs are replies
  # for a window given up after a failure: those messages are re-sent.
  def handle_info({{_tag, _id}, ref, result}, state) when is_reference(ref) do
    case Map.pop(state.pending, ref) do
      {nil, _} ->
        {:noreply, state}

      {{seq, timer}, pending} ->
        Process.cancel_timer(timer, async: true, info: false)
        state = %{state | pending: pending}

        case result do
          :ok -> {:noreply, state |> mark_acked(seq) |> schedule_flush()}
          {:error, reason} -> {:noreply, fail(state, reason)}
          other -> {:noreply, fail(state, {:unexpected_reply, other})}
        end
    end
  end

  def handle_info(msg, state) do
    Logger.debug("uplink: ignoring #{inspect(msg)}")
    {:noreply, state}
  end

  # Window -----------------------------------------------------------------

  # Sends from the outbox until the window is full or the outbox has
  # nothing more past the window. With an empty window it starts from the
  # lowest queued seq.
  defp fill(%{mode: :backoff} = state), do: state

  defp fill(state) do
    free = state.max_inflight - :queue.len(state.window)

    state =
      if free > 0 do
        after_seq = if :queue.is_empty(state.window), do: -1, else: state.last_sent
        free |> Queue.peek(after: after_seq) |> send_all(state)
      else
        state
      end

    cond do
      state.mode == :backoff -> state
      :queue.is_empty(state.window) -> schedule(state, state.idle_ms)
      true -> state
    end
  end

  defp send_all([], state), do: state

  defp send_all([envelope | rest], state) do
    seq = envelope["seq"]

    case publish(envelope, state) do
      {:ok, ref} ->
        timer = Process.send_after(self(), {:ack_timeout, ref}, state.ack_timeout)

        state = %{
          state
          | window: :queue.in(seq, state.window),
            pending: Map.put(state.pending, ref, {seq, timer}),
            last_sent: seq
        }

        send_all(rest, state)

      {:error, reason} ->
        fail(state, reason)
    end
  end

  defp publish(envelope, state) do
    state.publisher.publish_async(
      Message.topic(envelope),
      Message.encode!(envelope),
      state.publisher_opts
    )
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # Records a PUBACK and moves the contiguous acked prefix of the window
  # to `to_ack`.
  defp mark_acked(state, seq), do: pop_prefix(%{state | acked: MapSet.put(state.acked, seq)})

  defp pop_prefix(state) do
    with {:value, seq} <- :queue.peek(state.window),
         true <- MapSet.member?(state.acked, seq) do
      pop_prefix(%{
        state
        | window: :queue.drop(state.window),
          acked: MapSet.delete(state.acked, seq),
          to_ack: [seq | state.to_ack]
      })
    else
      _ -> state
    end
  end

  # Deleting is deferred to a :flush message so that every PUBACK already in
  # the mailbox is handled first and they share one transaction.
  defp schedule_flush(%{to_ack: []} = state), do: state
  defp schedule_flush(%{flush_scheduled?: true} = state), do: state

  defp schedule_flush(state) do
    send(self(), :flush)
    %{state | flush_scheduled?: true}
  end

  defp flush(%{to_ack: []} = state), do: state

  defp flush(state) do
    n = length(state.to_ack)
    :ok = state.to_ack |> Enum.reverse() |> Queue.ack()
    Health.report_ok("uplink", n)
    state = %{state | to_ack: [], streak: state.streak + n}

    if state.streak >= state.max_inflight or :queue.is_empty(state.window) do
      %{state | backoff: state.backoff_min}
    else
      state
    end
  end

  defp fail(state, reason) do
    state = flush(state)

    for {_ref, {_seq, timer}} <- state.pending do
      Process.cancel_timer(timer, async: true, info: false)
    end

    resend = :queue.to_list(state.window)
    delay = state.backoff

    Logger.warning(
      "uplink: publish failed (#{inspect(reason)}), " <>
        "re-sending #{length(resend)} unacked from seq #{inspect(List.first(resend))} " <>
        "in #{delay} ms"
    )

    Health.report_error("uplink", reason)

    state = %{
      state
      | mode: :backoff,
        window: :queue.new(),
        pending: %{},
        acked: MapSet.new(),
        last_sent: nil,
        streak: 0,
        backoff: min(state.backoff * 2, state.backoff_max)
    }

    schedule(state, delay)
  end

  defp schedule(state, ms) do
    state = cancel_timer(state)
    %{state | timer: Process.send_after(self(), :drain, ms)}
  end

  defp cancel_timer(%{timer: nil} = state), do: state

  defp cancel_timer(%{timer: ref} = state) do
    Process.cancel_timer(ref)
    %{state | timer: nil}
  end
end
