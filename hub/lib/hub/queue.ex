defmodule Hub.Queue do
  @moduledoc """
  Durable outbox in SQLite (`Hub.Store`). Every envelope goes in here first;
  `Hub.Uplink` takes them out in seq order and acks each one only after the
  server confirmed it. Nothing is lost on restart: a row is deleted only by
  `ack/1`.

  `push/1` is the normal entry point: it allocates the next seq for the
  device, stamps the envelope with it and with the database's stream id, validates it and inserts it in one
  transaction, so seq order and insertion order are always the same.
  """

  alias Hub.{Message, Seq, Store}

  # The server closes the WebSocket on a frame over 64 KB, so a bigger
  # envelope could never be delivered and would block everything behind it.
  # 60,000 bytes leaves room for the channel's framing around the payload.
  @max_envelope_bytes 60_000

  @doc """
  Stamps a reading with the next seq for its device and enqueues it.

  `attrs` holds `:device`, `:source`, `:type`, `:data` and optionally `:ts`
  (defaults to now, UTC). If the envelope fails validation nothing is
  written and no seq is consumed.
  """
  @spec push(map() | keyword()) :: {:ok, Message.t()} | {:error, term()}
  def push(attrs) do
    attrs = Map.new(attrs)

    Store.transaction(fn conn ->
      seq = Seq.next(conn, Map.fetch!(attrs, :device))
      stamped = attrs |> Map.put(:seq, seq) |> Map.put(:stream, Store.stream(conn))

      with {:ok, envelope} <- stamped |> Message.new() |> validate() do
        insert(conn, envelope)
      end
    end)
  end

  @doc """
  Enqueues an already stamped envelope. It is validated first; a seq that is
  already in the outbox is rejected with `{:error, :duplicate_seq}`. The
  device's seq counter is moved forward past it.
  """
  @spec enqueue(Message.t()) :: {:ok, Message.t()} | {:error, term()}
  def enqueue(envelope) do
    with {:ok, envelope} <- validate(envelope) do
      Store.transaction(fn conn ->
        Store.query!(
          conn,
          """
          INSERT INTO seq (device, value) VALUES (?1, ?2)
          ON CONFLICT (device) DO UPDATE SET value = MAX(value, excluded.value)
          """,
          [envelope["device"], envelope["seq"]]
        )

        insert(conn, envelope)
      end)
    end
  end

  @doc """
  Up to `n` queued envelopes, lowest seq first. Does not remove them.

  With `after: seq` only envelopes with a higher seq are returned (the
  uplink uses it to fill its window past what is already in flight).
  """
  @spec peek(pos_integer(), [{:after, integer()}]) :: [Message.t()]
  def peek(n, opts \\ []) when is_integer(n) and n > 0 do
    after_seq = Keyword.get(opts, :after, -1)

    Store.transaction(fn conn ->
      conn
      |> Store.query!("SELECT payload FROM outbox WHERE seq > ?1 ORDER BY seq LIMIT ?2", [
        after_seq,
        n
      ])
      |> Enum.map(fn [payload] -> Jason.decode!(payload) end)
    end)
  end

  @doc "Removes the given seqs from the outbox. Unknown seqs are ignored."
  @spec ack([non_neg_integer()]) :: :ok
  def ack([]), do: :ok

  def ack(seqs) when is_list(seqs) do
    Store.transaction(fn conn ->
      Enum.each(seqs, &Store.query!(conn, "DELETE FROM outbox WHERE seq = ?1", [&1]))
      :ok
    end)
  end

  @doc "Number of envelopes waiting."
  @spec depth() :: non_neg_integer()
  def depth do
    Store.transaction(fn conn ->
      [[n]] = Store.query!(conn, "SELECT COUNT(*) FROM outbox")
      n
    end)
  end

  defp validate(envelope) do
    case Message.validate(envelope) do
      {:ok, envelope} -> check_size(envelope)
      {:error, errors} -> {:error, {:invalid, errors}}
    end
  end

  defp check_size(envelope) do
    case envelope |> Message.encode!() |> byte_size() do
      size when size > @max_envelope_bytes -> {:error, {:too_large, size}}
      _size -> {:ok, envelope}
    end
  end

  defp insert(conn, %{"seq" => seq} = envelope) do
    case Store.query!(conn, "SELECT 1 FROM outbox WHERE seq = ?1", [seq]) do
      [] ->
        Store.query!(
          conn,
          """
          INSERT INTO outbox (seq, device, source, payload, enqueued_at)
          VALUES (?1, ?2, ?3, ?4, ?5)
          """,
          [
            seq,
            envelope["device"],
            envelope["source"],
            Message.encode!(envelope),
            System.os_time(:millisecond)
          ]
        )

        {:ok, envelope}

      _ ->
        {:error, :duplicate_seq}
    end
  end
end
