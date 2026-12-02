defmodule Hub.Replay do
  @moduledoc """
  Replays recorded readings from a JSONL file through the normal path
  (runner → queue → uplink), so the hub runs with no hardware (CD-06).

  Each line is one JSON object:

      {"offset_ms": 1500, "source": "obd", "type": "obd.snapshot", "data": {...}}

  `offset_ms` is the time since the start of the recording. Readings are
  emitted once `offset_ms` has elapsed (scaled by `:speed`) and get a fresh
  `ts` and `seq` like any live reading.

  Options:

    * `:path` - JSONL file (default: the bundled `priv/replay/sample.jsonl`)
    * `:speed` - playback rate, `2.0` is twice as fast (default `1.0`)
    * `:loop` - start over at the end (default `false`)
    * `:loop_gap_ms` - recording time between the last line and the restart
      (default 1000)
    * `:clock` - zero-arity function returning milliseconds (tests)
  """

  @behaviour Hub.Source

  alias Hub.Message

  @impl true
  def source_id, do: "hub"

  @impl true
  def name, do: "replay"

  @impl true
  def default_interval_ms, do: 100

  @doc "Path of the bundled sample recording."
  @spec sample_path() :: Path.t()
  def sample_path, do: Application.app_dir(:hub, "priv/replay/sample.jsonl")

  @impl true
  def init(opts) do
    path = Keyword.get_lazy(opts, :path, &sample_path/0)
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:millisecond) end)

    with {:ok, events} <- load(path) do
      last = events |> List.last(%{offset_ms: 0}) |> Map.fetch!(:offset_ms)

      {:ok,
       %{
         events: events,
         pending: events,
         clock: clock,
         started_at: clock.(),
         base_ms: 0,
         cycle_ms: last + Keyword.get(opts, :loop_gap_ms, 1_000),
         speed: Keyword.get(opts, :speed, 1.0),
         loop: Keyword.get(opts, :loop, false)
       }}
    end
  end

  @impl true
  def poll(state) do
    elapsed = (state.clock.() - state.started_at) * state.speed
    {due, state} = take_due(state, elapsed, [])
    {:ok, Enum.map(due, &{&1.source, &1.type, &1.data}), state}
  end

  @doc """
  Parses a JSONL recording. Returns events sorted by `offset_ms`, or the
  first bad line as `{:error, {:bad_line, line_no, reason}}`.
  """
  @spec load(Path.t()) :: {:ok, [map()]} | {:error, term()}
  def load(path) do
    with {:ok, body} <- File.read(path),
         {:ok, events} <- parse_lines(body) do
      {:ok, events |> Enum.reverse() |> Enum.sort_by(& &1.offset_ms)}
    end
  end

  # Returns the events in reverse file order.
  defp parse_lines(body) do
    body
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reject(fn {line, _} -> String.trim(line) == "" end)
    |> Enum.reduce_while({:ok, []}, fn {line, n}, {:ok, acc} ->
      case parse_line(line) do
        {:ok, event} -> {:cont, {:ok, [event | acc]}}
        {:error, reason} -> {:halt, {:error, {:bad_line, n, reason}}}
      end
    end)
  end

  defp parse_line(line) do
    sources = Message.sources()

    case Jason.decode(line) do
      {:ok, %{"offset_ms" => offset, "source" => source, "type" => type, "data" => %{} = data}}
      when is_integer(offset) and offset >= 0 and is_binary(type) ->
        if source in sources,
          do: {:ok, %{offset_ms: offset, source: source, type: type, data: data}},
          else: {:error, {:unknown_source, source}}

      {:ok, _} ->
        {:error, :expected_offset_ms_source_type_data}

      {:error, e} ->
        {:error, {:json, Exception.message(e)}}
    end
  end

  # Wraps around at most once per poll, so a huge elapsed time (or a
  # zero-length recording) cannot spin.
  defp take_due(state, elapsed, acc, wrap? \\ true)

  defp take_due(%{pending: [e | rest]} = state, elapsed, acc, wrap?) do
    if state.base_ms + e.offset_ms <= elapsed,
      do: take_due(%{state | pending: rest}, elapsed, [e | acc], wrap?),
      else: {Enum.reverse(acc), state}
  end

  defp take_due(%{pending: [], loop: true, events: [_ | _]} = state, elapsed, acc, true) do
    if state.base_ms + state.cycle_ms <= elapsed do
      state = %{state | pending: state.events, base_ms: state.base_ms + state.cycle_ms}
      take_due(state, elapsed, acc, false)
    else
      {Enum.reverse(acc), state}
    end
  end

  defp take_due(state, _elapsed, acc, _wrap?), do: {Enum.reverse(acc), state}
end
