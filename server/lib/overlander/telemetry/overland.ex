defmodule Overlander.Telemetry.Overland do
  @moduledoc """
  Turns the phone's Overland batches into contract envelopes and stores them.

  Overland (iOS) posts `{"locations": [GeoJSON Feature, ...]}`. Each Feature
  becomes one `iphone.location` envelope:

    * `device` and `stream` come from the ingest token, never from the payload.
      `stream` is a random id stored with the token, so a new token (new phone,
      reinstall) starts a new stream, as the contract describes.
    * `seq` is the Feature's timestamp in milliseconds since the Unix epoch
      (UTC). Overland has no counter of its own and resends a whole batch until
      it gets `{"result":"ok"}`; deriving `seq` from the timestamp makes every
      resent point hit the server's `(device, stream, seq)` dedupe. Two points
      with the same millisecond are treated as the same reading.
    * `ts` is the same instant in UTC with a trailing `Z`, at millisecond
      precision, whatever offset the phone wrote.

  `data` carries `lat`, `lon`, `altitude_m`, `speed_kmh` (from m/s; left out
  when Overland reports a negative speed, meaning unknown), `accuracy_m`
  (horizontal), `motion`, `battery_pct` (0-100) and `battery_state`. Keys
  without a usable value are left out.

  A point that cannot be turned into a valid envelope is logged and skipped:
  it would fail the same way on every retry, so it must not hold back the
  rest of the batch.
  """

  require Logger

  alias Overlander.Telemetry
  alias Overlander.Telemetry.IngestToken

  @max_batch 1_000
  @type_name "iphone.location"

  @type summary :: %{
          inserted: non_neg_integer(),
          duplicate: non_neg_integer(),
          skipped: non_neg_integer()
        }

  @doc "Most locations accepted in one request."
  @spec max_batch() :: pos_integer()
  def max_batch, do: @max_batch

  @doc """
  Stores every valid point of a batch for `token`. Each point is stored on its
  own and is idempotent, so a batch that fails halfway (and is then resent by
  the phone) ends up stored exactly once.
  """
  @spec ingest_batch([term()], IngestToken.t()) :: summary()
  def ingest_batch(features, %IngestToken{} = token) when is_list(features) do
    features
    |> Enum.with_index()
    |> Enum.reduce(%{inserted: 0, duplicate: 0, skipped: 0}, fn {feature, index}, acc ->
      outcome = ingest_one(feature, token, index)
      Map.update!(acc, outcome, &(&1 + 1))
    end)
  end

  @doc "Builds the contract envelope for one Overland Feature."
  @spec to_envelope(term(), IngestToken.t()) :: {:ok, map()} | {:error, term()}
  def to_envelope(feature, %IngestToken{device: device, stream: stream}) do
    with {:ok, props} <- properties(feature),
         {:ok, lon, lat} <- coordinates(feature),
         {:ok, ts_ms} <- timestamp_ms(props["timestamp"]) do
      {:ok,
       %{
         "v" => 1,
         "source" => "iphone",
         "device" => device,
         "stream" => stream,
         "ts" => ts_ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601(),
         "seq" => ts_ms,
         "type" => @type_name,
         "data" => data(lat, lon, props)
       }}
    end
  end

  defp ingest_one(feature, token, index) do
    with {:ok, envelope} <- to_envelope(feature, token),
         {:ok, outcome, _reading} <- Telemetry.ingest(envelope) do
      outcome
    else
      {:error, reason} ->
        Logger.warning(
          "overland: skipped point #{index} from #{token.device}: #{inspect(reason)}"
        )

        :skipped
    end
  end

  defp properties(%{"properties" => props}) when is_map(props), do: {:ok, props}
  defp properties(_feature), do: {:error, :missing_properties}

  defp coordinates(%{"geometry" => %{"coordinates" => [lon, lat | _altitude]}})
       when is_number(lon) and is_number(lat) and lon >= -180 and lon <= 180 and lat >= -90 and
              lat <= 90,
       do: {:ok, lon, lat}

  defp coordinates(_feature), do: {:error, :invalid_coordinates}

  defp timestamp_ms(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> non_negative(DateTime.to_unix(datetime, :millisecond))
      {:error, reason} -> {:error, {:invalid_timestamp, reason}}
    end
  end

  defp timestamp_ms(_value), do: {:error, {:invalid_timestamp, :missing}}

  defp non_negative(ms) when ms >= 0, do: {:ok, ms}
  defp non_negative(_ms), do: {:error, {:invalid_timestamp, :before_epoch}}

  defp data(lat, lon, props) do
    [
      {"lat", lat},
      {"lon", lon},
      {"altitude_m", number(props["altitude"])},
      {"speed_kmh", speed_kmh(props["speed"])},
      {"accuracy_m", non_negative_number(props["horizontal_accuracy"])},
      {"motion", motion(props["motion"])},
      {"battery_pct", battery_pct(props["battery_level"])},
      {"battery_state", string(props["battery_state"])}
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp number(value) when is_number(value), do: value
  defp number(_value), do: nil

  defp non_negative_number(value) when is_number(value) and value >= 0, do: value
  defp non_negative_number(_value), do: nil

  # Overland sends m/s and -1 when the speed is unknown.
  defp speed_kmh(mps) when is_number(mps) and mps >= 0, do: Float.round(mps * 3.6, 1)
  defp speed_kmh(_mps), do: nil

  # 0.0-1.0 on the phone; iOS reports -1 when the level is unknown.
  defp battery_pct(level) when is_number(level) and level >= 0 and level <= 1,
    do: round(level * 100)

  defp battery_pct(_level), do: nil

  defp motion(list) when is_list(list), do: Enum.filter(list, &is_binary/1)
  defp motion(_value), do: nil

  defp string(value) when is_binary(value) and value != "", do: value
  defp string(_value), do: nil
end
