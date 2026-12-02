defmodule Overlander.Health do
  @moduledoc """
  Turns the latest reading of each source into a tile: fresh, stale or never
  seen. A stale source is never shown as if its last value were current (PL-01).
  """

  alias Overlander.Contracts.Message
  alias Overlander.Telemetry
  alias Overlander.Telemetry.Reading

  defmodule Tile do
    @moduledoc "Health of one source at a point in time."
    @enforce_keys [:source, :status]
    defstruct [:source, :status, :age_seconds, :reading, :headline]

    @type status :: :fresh | :stale | :never
    @type t :: %__MODULE__{
            source: String.t(),
            status: status(),
            age_seconds: non_neg_integer() | nil,
            reading: Overlander.Telemetry.Reading.t() | nil,
            headline: String.t() | nil
          }
  end

  # Sources the server itself does not report on as a tile.
  @not_tiles ["server"]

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

  @doc "One tile per source, built from the stored readings."
  @spec snapshot(DateTime.t()) :: [Tile.t()]
  def snapshot(now \\ DateTime.utc_now()) do
    latest = Telemetry.latest_by_source()
    Enum.map(tile_sources(), &tile(&1, Map.get(latest, &1), now))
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
