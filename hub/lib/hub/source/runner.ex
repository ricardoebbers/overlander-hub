defmodule Hub.Source.Runner do
  @moduledoc """
  Polls one `Hub.Source` on its interval and enqueues what it reads.

  * `{:error, reason, state}` from `poll/1` goes to `Hub.Health` and the
    runner carries on.
  * An `init/1` failure (error or exception) is reported to `Hub.Health`
    and retried after the interval, so a missing device never stops the hub
    from booting.
  * An exception in `poll/1` is reported to `Hub.Health` and then crashes
    the runner, so its supervisor restarts it with a fresh `init/1`.
  * An envelope that fails the contract is reported as an error and dropped;
    it never reaches the queue.
  """

  use GenServer, restart: :permanent

  require Logger

  alias Hub.{Health, Queue}

  @doc """
  `{module, opts}` plus runner options: `:device` (required), `:interval_ms`,
  `:name`.
  """
  def start_link({module, opts}) do
    GenServer.start_link(__MODULE__, {module, opts})
  end

  def child_spec({module, opts}) do
    %{
      id: {__MODULE__, health_name(module, opts)},
      start: {__MODULE__, :start_link, [{module, opts}]}
    }
  end

  @doc "Name used for this source in `Hub.Health`."
  @spec health_name(module(), keyword()) :: String.t()
  def health_name(module, opts) do
    Keyword.get_lazy(opts, :name, fn ->
      Code.ensure_loaded(module)
      if function_exported?(module, :name, 0), do: module.name(), else: module.source_id()
    end)
  end

  @impl true
  def init({module, opts}) do
    name = health_name(module, opts)
    Health.register(name)

    {runner_opts, source_opts} = Keyword.split(opts, [:device, :interval_ms, :name])

    state = %{
      module: module,
      name: name,
      device: Keyword.fetch!(runner_opts, :device),
      interval: Keyword.get_lazy(runner_opts, :interval_ms, &module.default_interval_ms/0),
      source_opts: source_opts,
      source_state: nil,
      initialized?: false
    }

    send(self(), :poll)
    {:ok, state}
  end

  @impl true
  def handle_info(:poll, %{initialized?: false} = state) do
    case safe_init(state.module, state.source_opts) do
      {:ok, source_state} ->
        handle_info(:poll, %{state | source_state: source_state, initialized?: true})

      {:error, reason} ->
        Health.report_down(state.name, {:init_failed, reason})
        schedule(state.interval)
        {:noreply, state}
    end
  end

  def handle_info(:poll, state) do
    schedule(state.interval)
    {:noreply, poll(state)}
  end

  defp poll(%{module: module, name: name} = state) do
    case module.poll(state.source_state) do
      {:ok, readings, source_state} ->
        enqueue(readings, state)
        %{state | source_state: source_state}

      {:error, reason, source_state} ->
        Health.report_error(name, reason)
        %{state | source_state: source_state}
    end
  rescue
    e ->
      Health.report_down(name, {:exception, Exception.message(e)})
      reraise e, __STACKTRACE__
  end

  defp enqueue(readings, state) do
    {ok, failed} =
      readings
      |> Enum.map(&push(&1, state))
      |> Enum.split_with(&match?({:ok, _}, &1))

    Enum.each(failed, fn {:error, reason} ->
      Logger.warning("source #{state.name}: reading rejected: #{inspect(reason)}")
      Health.report_error(state.name, {:rejected, reason})
    end)

    if failed == [], do: Health.report_ok(state.name, length(ok))
  end

  # The timestamp is taken inside the queue transaction, so ts never goes
  # backwards as seq goes up.
  defp push({type, data}, state), do: push({state.module.source_id(), type, data}, state)

  defp push({source, type, data}, state) do
    Queue.push(device: state.device, source: source, type: type, data: data)
  end

  defp push(other, _state), do: {:error, {:bad_reading, other}}

  defp safe_init(module, opts) do
    module.init(opts)
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  defp schedule(ms), do: Process.send_after(self(), :poll, ms)
end
