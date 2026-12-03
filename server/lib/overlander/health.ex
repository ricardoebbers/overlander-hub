defmodule Overlander.Health do
  @moduledoc """
  Turns the latest reading of each source into a tile: fresh, stale or never
  seen. A stale source is never shown as if its last value were current (PL-01).

  Each tile also gets a level for the status band, judged against the state
  the owner expects the car to be in (driving, parked, hotel):

    * `:green` - reporting.
    * `:yellow` - stale (`:late`).
    * `:red` - silent for 5 times its stale limit (`:stopped`).
    * `:grey` - off on purpose in the expected state (`:off`), or never seen
      (`:no_data`).

  A car source that is yellow or red while the car hub is silent too gets the
  reason `:hub_silent`, so the board points at the hub first. `judge/2` and
  `band/1` are pure, so alerts can reuse them.
  """

  import Ecto.Query

  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Message
  alias Overlander.Repo
  alias Overlander.Telemetry
  alias Overlander.Telemetry.Reading

  defmodule Tile do
    @moduledoc "Health of one source at a point in time."
    @enforce_keys [:source, :status]
    defstruct [:source, :status, :age_seconds, :reading, :headline, :level, :reason]

    @type status :: :fresh | :stale | :never
    @type level :: :green | :yellow | :red | :grey
    @type reason :: :late | :stopped | :hub_silent | :off | :no_data | nil
    @type t :: %__MODULE__{
            source: String.t(),
            status: status(),
            age_seconds: non_neg_integer() | nil,
            reading: Overlander.Telemetry.Reading.t() | nil,
            headline: String.t() | nil,
            level: level() | nil,
            reason: reason()
          }
  end

  # Sources the server itself does not report on as a tile.
  @not_tiles ["server"]

  # Every other source reaches the server through the car hub.
  @not_via_hub ["hub", "iphone"]

  # A stale source turns red once it has been silent this many times its
  # stale limit (`stale_after/1`).
  @stopped_after_stale_periods 5

  # Sources that are off on purpose in each expected state: grey, not red.
  # shortcut: guessed without the hardware, revisit after real nights parked and at a lodging (#81)
  @off_when %{
    "driving" => [],
    "parked" => ["obd", "dashcam"],
    "hotel" => ["hub", "obd", "imu", "dashcam", "im4c", "starlink", "bluetti"]
  }
  @expected_states ["driving", "parked", "hotel"]

  # First key found wins; it is the one number a person glances at.
  @headline_keys %{
    "hub" => [{"queue_depth", "fila"}],
    "starlink" => [{"latency_ms", "ms"}],
    "bluetti" => [{"soc_pct", "%"}],
    "obd" => [{"speed_kmh", "km/h"}],
    "imu" => [{"az", "g"}],
    "iphone" => [{"battery_pct", "%"}]
  }

  @doc "Sources that get a tile, in contract order."
  @spec tile_sources() :: [String.t()]
  def tile_sources, do: Message.sources() -- @not_tiles

  @doc "States the owner can say the car is in."
  @spec expected_states() :: [String.t()]
  def expected_states, do: @expected_states

  @doc "One tile per source, built from the stored readings and judged against `expected`."
  @spec snapshot(String.t(), DateTime.t()) :: [Tile.t()]
  def snapshot(expected \\ "driving", now \\ DateTime.utc_now()) do
    latest = Telemetry.latest_by_source()

    tile_sources()
    |> Enum.map(&tile(&1, Map.get(latest, &1), now))
    |> judge(expected)
  end

  @doc "Tile for one source given its latest reading (or nil)."
  @spec tile(String.t(), Reading.t() | nil, DateTime.t()) :: Tile.t()
  def tile(source, nil, _now), do: %Tile{source: source, status: :never}

  def tile(source, %Reading{} = reading, now) do
    age = max(DateTime.diff(now, reading.ts, :second), 0)
    fresh? = age <= stale_after(source)

    %Tile{
      source: source,
      status: if(fresh?, do: :fresh, else: :stale),
      age_seconds: age,
      reading: reading,
      headline: if(fresh?, do: headline(source, reading.data), else: nil)
    }
  end

  @doc "Sets each tile's level and reason for the `expected` state."
  @spec judge([Tile.t()], String.t()) :: [Tile.t()]
  def judge(tiles, expected) do
    off = Map.fetch!(@off_when, expected)
    hub = Enum.find(tiles, &(&1.source == "hub"))
    hub_silent? = hub != nil and hub.status == :stale and "hub" not in off

    Enum.map(tiles, fn tile ->
      {level, reason} = assess(tile, tile.source in off, hub_silent?)
      %{tile | level: level, reason: reason}
    end)
  end

  defp assess(_tile, true = _off?, _hub_silent?), do: {:grey, :off}
  defp assess(%Tile{status: :never}, _off?, _hub_silent?), do: {:grey, :no_data}
  defp assess(%Tile{status: :fresh}, _off?, _hub_silent?), do: {:green, nil}

  defp assess(%Tile{source: source, age_seconds: age}, _off?, hub_silent?) do
    level = if age > @stopped_after_stale_periods * stale_after(source), do: :red, else: :yellow

    cond do
      hub_silent? and source not in @not_via_hub -> {level, :hub_silent}
      level == :red -> {:red, :stopped}
      true -> {:yellow, :late}
    end
  end

  @doc "The band's level: the worst tile level; grey when every tile is grey."
  @spec band([Tile.t()]) :: Tile.level()
  def band(tiles) do
    levels = Enum.map(tiles, & &1.level)
    Enum.find([:red, :yellow, :green], :grey, &(&1 in levels))
  end

  @doc """
  The state the owner last said the car is in; driving until they say
  otherwise. With `until`, the one they had said by then (a delayed reader's
  dashboard must not show that the car was parked since).
  """
  @spec expected_state(DateTime.t() | nil) :: String.t()
  def expected_state(until \\ nil) do
    from(e in "health_expected_states", order_by: [desc: e.id], limit: 1, select: e.state)
    |> then(&if(until, do: where(&1, [e], e.inserted_at <= ^until), else: &1))
    |> Repo.one() || "driving"
  end

  @doc "The owner says which state the car is in."
  @spec set_expected_state(Scope.t(), String.t()) :: :ok | {:error, :forbidden | :invalid}
  def set_expected_state(%Scope{} = scope, state) when state in @expected_states do
    if Scope.owner?(scope) do
      {1, _} =
        Repo.insert_all("health_expected_states", [
          %{state: state, inserted_at: DateTime.utc_now()}
        ])

      :ok
    else
      {:error, :forbidden}
    end
  end

  def set_expected_state(%Scope{}, _state), do: {:error, :invalid}

  @doc "Seconds a source may stay silent before it counts as stale."
  @spec stale_after(String.t()) :: pos_integer()
  def stale_after(source) do
    :overlander
    |> Application.get_env(:health_stale_after_seconds, %{})
    |> Map.get(source, 60)
  end

  defp headline(source, data) do
    @headline_keys
    |> Map.get(source, [])
    |> Enum.find_value(fn {key, unit} ->
      case Map.get(data, key) do
        value when is_number(value) -> "#{format_number(value)} #{unit}"
        _ -> nil
      end
    end)
  end

  defp format_number(value) when is_integer(value), do: Integer.to_string(value)
  defp format_number(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 1)
end
