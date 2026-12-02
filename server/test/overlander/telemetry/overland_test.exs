defmodule Overlander.Telemetry.OverlandTest do
  use Overlander.DataCase, async: true

  alias Overlander.Contracts.Message
  alias Overlander.Health
  alias Overlander.Telemetry.IngestTokens
  alias Overlander.Telemetry.Overland

  setup do
    {:ok, _raw, token} = IngestTokens.create("Test phone", "test-phone")
    %{token: token}
  end

  defp feature(props) do
    %{
      "type" => "Feature",
      "geometry" => %{"type" => "Point", "coordinates" => [-121.4, -41.2]},
      "properties" => Map.merge(%{"timestamp" => "2026-12-01T14:00:00Z"}, props)
    }
  end

  test "builds an envelope that satisfies the contract", %{token: token} do
    assert {:ok, envelope} = Overland.to_envelope(feature(%{"speed" => 10}), token)
    assert {:ok, _} = Message.validate(envelope)
    assert envelope["ts"] == "2026-12-01T14:00:00.000Z"
    assert envelope["seq"] == 1_796_133_600_000
    assert envelope["data"]["speed_kmh"] == 36.0
  end

  test "leaves out values the phone marks as unknown", %{token: token} do
    props = %{"battery_level" => -1, "horizontal_accuracy" => -1, "speed" => -1, "motion" => nil}
    assert {:ok, %{"data" => data}} = Overland.to_envelope(feature(props), token)
    assert data == %{"lat" => -41.2, "lon" => -121.4}
  end

  test "rejects timestamps before 1970, since seq cannot be negative", %{token: token} do
    assert {:error, {:invalid_timestamp, :before_epoch}} =
             Overland.to_envelope(feature(%{"timestamp" => "1969-12-31T23:59:59Z"}), token)
  end

  test "a fresh phone point shows its battery on the health board", %{token: token} do
    now = DateTime.utc_now() |> DateTime.to_iso8601()
    props = %{"timestamp" => now, "battery_level" => 0.57}

    assert %{inserted: 1, skipped: 0} = Overland.ingest_batch([feature(props)], token)

    assert %{status: :fresh, headline: "57 %"} =
             Enum.find(Health.snapshot(), &(&1.source == "iphone"))
  end
end
