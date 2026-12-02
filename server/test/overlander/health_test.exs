defmodule Overlander.HealthTest do
  use Overlander.DataCase, async: true

  import Overlander.EnvelopeFixtures

  alias Overlander.Health
  alias Overlander.Telemetry

  test "every source starts as never seen" do
    tiles = Health.snapshot()

    assert Enum.map(tiles, & &1.source) == Health.tile_sources()
    assert Enum.all?(tiles, &(&1.status == :never))
    refute "server" in Health.tile_sources()
  end

  test "a recent reading is fresh and shows its headline" do
    {:ok, :inserted, _} =
      Telemetry.ingest(envelope(%{"ts" => ts_ago(2), "data" => %{"speed_kmh" => 92}}))

    tile = Enum.find(Health.snapshot(), &(&1.source == "obd"))

    assert tile.status == :fresh
    assert tile.headline == "92 km/h"
  end

  test "an old reading is stale and hides its last value (PL-01)" do
    {:ok, :inserted, _} =
      Telemetry.ingest(envelope(%{"ts" => ts_ago(600), "data" => %{"speed_kmh" => 92}}))

    tile = Enum.find(Health.snapshot(), &(&1.source == "obd"))

    assert tile.status == :stale
    assert tile.headline == nil
    assert tile.age_seconds >= 600
  end

  test "a reading timestamped in the future counts as age zero" do
    {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(-30)}))

    tile = Enum.find(Health.snapshot(), &(&1.source == "obd"))

    assert tile.age_seconds == 0
  end
end
