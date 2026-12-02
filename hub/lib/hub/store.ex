defmodule Hub.Store do
  @moduledoc """
  Owns the hub's SQLite database (`<data_dir>/hub.db`).

  A single process holds the connection and runs every statement, so writes
  are serialized and `Hub.Seq` plus `Hub.Queue` can share one transaction
  (allocate a seq and insert the envelope atomically).

  The database runs in WAL mode with `synchronous=FULL`: a committed enqueue
  survives a power cut.
  """

  use GenServer

  alias Exqlite.Sqlite3

  @type conn :: Sqlite3.db()

  @schema [
    """
    CREATE TABLE IF NOT EXISTS seq (
      device TEXT PRIMARY KEY,
      value INTEGER NOT NULL
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS outbox (
      seq INTEGER PRIMARY KEY,
      device TEXT NOT NULL,
      source TEXT NOT NULL,
      payload TEXT NOT NULL,
      enqueued_at INTEGER NOT NULL
    )
    """
  ]

  @doc """
  Options: `:data_dir` (required), `:name` (default `#{inspect(__MODULE__)}`).
  """
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Path of the database file inside `data_dir`."
  @spec db_path(Path.t()) :: Path.t()
  def db_path(data_dir), do: Path.join(data_dir, "hub.db")

  @doc """
  Runs `fun.(conn)` inside the store process, in a transaction. The
  transaction rolls back if `fun` returns `{:error, _}` or raises.
  """
  @spec transaction((conn() -> result)) :: result when result: term()
  def transaction(fun), do: GenServer.call(__MODULE__, {:transaction, fun})

  @doc """
  Id of this database's stream (contract field `stream`). Created once, with
  the database, so a fresh install or a spare card always gets a new one.
  """
  @spec stream(conn()) :: String.t()
  def stream(conn) do
    [[id]] = query!(conn, "SELECT value FROM meta WHERE key = 'stream'")
    id
  end

  @doc "Runs a statement and returns all rows."
  @spec query!(conn(), String.t(), list()) :: [list()]
  def query!(conn, sql, args \\ []) do
    {:ok, stmt} = Sqlite3.prepare(conn, sql)

    try do
      :ok = Sqlite3.bind(stmt, args)
      {:ok, rows} = Sqlite3.fetch_all(conn, stmt)
      rows
    after
      Sqlite3.release(conn, stmt)
    end
  end

  @impl true
  def init(opts) do
    data_dir = Keyword.fetch!(opts, :data_dir)
    File.mkdir_p!(data_dir)
    {:ok, conn} = Sqlite3.open(db_path(data_dir))

    :ok = Sqlite3.execute(conn, "PRAGMA journal_mode=WAL")
    :ok = Sqlite3.execute(conn, "PRAGMA synchronous=FULL")
    Enum.each(@schema, &(:ok = Sqlite3.execute(conn, &1)))
    ensure_stream!(conn)

    {:ok, %{conn: conn}}
  end

  @impl true
  def handle_call({:transaction, fun}, _from, %{conn: conn} = state) do
    :ok = Sqlite3.execute(conn, "BEGIN IMMEDIATE")

    try do
      fun.(conn)
    rescue
      e ->
        :ok = Sqlite3.execute(conn, "ROLLBACK")
        {:reply, {:error, {:exception, Exception.message(e)}}, state}
    else
      {:error, _} = error ->
        :ok = Sqlite3.execute(conn, "ROLLBACK")
        {:reply, error, state}

      result ->
        :ok = Sqlite3.execute(conn, "COMMIT")
        {:reply, result, state}
    end
  end

  defp ensure_stream!(conn) do
    fresh_id = 8 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

    query!(conn, "INSERT INTO meta (key, value) VALUES ('stream', ?1) ON CONFLICT DO NOTHING", [
      fresh_id
    ])
  end

  @impl true
  def terminate(_reason, %{conn: conn}), do: Sqlite3.close(conn)
end
