defmodule Hub.Health do
  @moduledoc """
  Per-source health: last reading time, last error and a status.

  Sources (through `Hub.Source.Runner`) and the uplink report here;
  `snapshot/0` returns the whole picture for a dashboard or a heartbeat.

  Status is one of:

    * `:starting` - registered, nothing read yet
    * `:ok` - the last poll produced readings (or nothing, without error)
    * `:error` - the last poll failed
    * `:down` - the process crashed or stopped (it is being restarted)

  Reports are casts, so a slow or restarting Health never blocks a source.
  """

  use GenServer

  @type status :: :starting | :ok | :error | :down
  @type entry :: %{
          status: status(),
          last_reading_at: DateTime.t() | nil,
          last_error: term(),
          last_error_at: DateTime.t() | nil,
          readings: non_neg_integer(),
          errors: non_neg_integer()
        }

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Marks a source as registered (status `:starting` unless already known)."
  @spec register(String.t()) :: :ok
  def register(name), do: cast({:register, name})

  @doc "Records `count` successful readings at `at`."
  @spec report_ok(String.t(), non_neg_integer(), DateTime.t()) :: :ok
  def report_ok(name, count \\ 1, at \\ DateTime.utc_now()), do: cast({:ok, name, count, at})

  @doc "Records an error."
  @spec report_error(String.t(), term(), DateTime.t()) :: :ok
  def report_error(name, reason, at \\ DateTime.utc_now()), do: cast({:error, name, reason, at})

  @doc "Records that a source process went down (crash or stop)."
  @spec report_down(String.t(), term(), DateTime.t()) :: :ok
  def report_down(name, reason, at \\ DateTime.utc_now()), do: cast({:down, name, reason, at})

  @doc "Sets a free-form status, e.g. for the uplink (`:ok`, `:error`)."
  @spec set_status(String.t(), status()) :: :ok
  def set_status(name, status), do: cast({:status, name, status})

  @doc "All entries, keyed by source name."
  @spec snapshot() :: %{String.t() => entry()}
  def snapshot, do: GenServer.call(__MODULE__, :snapshot)

  @doc "One entry, or `nil`."
  @spec get(String.t()) :: entry() | nil
  def get(name), do: Map.get(snapshot(), name)

  defp cast(msg) do
    GenServer.cast(__MODULE__, msg)
  end

  @impl true
  def init(:ok), do: {:ok, %{}}

  @impl true
  def handle_call(:snapshot, _from, state), do: {:reply, state, state}

  @impl true
  def handle_cast({:register, name}, state) do
    {:noreply, Map.put_new(state, name, new_entry())}
  end

  def handle_cast({:ok, name, count, at}, state) do
    {:noreply,
     update(state, name, fn e ->
       %{e | status: :ok, last_reading_at: at, readings: e.readings + count}
     end)}
  end

  def handle_cast({:error, name, reason, at}, state) do
    {:noreply, update(state, name, &record_error(&1, :error, reason, at))}
  end

  def handle_cast({:down, name, reason, at}, state) do
    {:noreply, update(state, name, &record_error(&1, :down, reason, at))}
  end

  def handle_cast({:status, name, status}, state) do
    {:noreply, update(state, name, &%{&1 | status: status})}
  end

  defp record_error(entry, status, reason, at) do
    %{entry | status: status, last_error: reason, last_error_at: at, errors: entry.errors + 1}
  end

  defp update(state, name, fun) do
    Map.update(state, name, fun.(new_entry()), fun)
  end

  defp new_entry do
    %{
      status: :starting,
      last_reading_at: nil,
      last_error: nil,
      last_error_at: nil,
      readings: 0,
      errors: 0
    }
  end
end
