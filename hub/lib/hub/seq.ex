defmodule Hub.Seq do
  @moduledoc """
  Per-device monotonic sequence numbers, persisted in SQLite (`Hub.Store`).

  The first value for a device is 0, or one past the highest seq still in the
  outbox if that is larger (so renaming the device with messages pending can
  never collide with them). Values never repeat for a device, across restarts.
  """

  alias Hub.Store

  @doc "Allocates and returns the next seq for `device`."
  @spec next(String.t()) :: non_neg_integer()
  def next(device), do: Store.transaction(&next(&1, device))

  @doc "Last allocated seq for `device`, or `nil` if none yet."
  @spec current(String.t()) :: non_neg_integer() | nil
  def current(device), do: Store.transaction(&current(&1, device))

  @doc false
  @spec next(Store.conn(), String.t()) :: non_neg_integer()
  def next(conn, device) do
    [[value]] =
      Store.query!(
        conn,
        """
        INSERT INTO seq (device, value)
        VALUES (?1, (SELECT COALESCE(MAX(seq) + 1, 0) FROM outbox))
        ON CONFLICT (device) DO UPDATE SET value = value + 1
        RETURNING value
        """,
        [device]
      )

    value
  end

  @doc false
  @spec current(Store.conn(), String.t()) :: non_neg_integer() | nil
  def current(conn, device) do
    case Store.query!(conn, "SELECT value FROM seq WHERE device = ?1", [device]) do
      [[value]] -> value
      [] -> nil
    end
  end
end
