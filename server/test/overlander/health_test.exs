defmodule Overlander.HealthTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.EnvelopeFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Health
  alias Overlander.Health.Tile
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

  describe "judge/2 and band/1" do
    # obd may be silent 10 s, the hub 90 s, the phone 300 s (config.exs).
    defp tiles(ages) do
      for source <- Health.tile_sources() do
        case Map.fetch(ages, source) do
          {:ok, age} -> %Tile{source: source, status: status(source, age), age_seconds: age}
          :error -> %Tile{source: source, status: :never}
        end
      end
    end

    defp status(source, age), do: if(age <= Health.stale_after(source), do: :fresh, else: :stale)

    defp judged(ages, expected \\ "driving") do
      ages |> tiles() |> Health.judge(expected) |> Map.new(&{&1.source, &1})
    end

    test "fresh is green, stale is yellow, five stale periods is red, never seen is grey" do
      t = judged(%{"hub" => 5, "iphone" => 400, "obd" => 51})

      assert {t["hub"].level, t["hub"].reason} == {:green, nil}
      assert {t["iphone"].level, t["iphone"].reason} == {:yellow, :late}
      assert {t["obd"].level, t["obd"].reason} == {:red, :stopped}
      assert {t["bluetti"].level, t["bluetti"].reason} == {:grey, :no_data}
    end

    test "a car source silent while the hub is silent points at the hub" do
      t = judged(%{"hub" => 120, "obd" => 15, "imu" => 600, "iphone" => 400})

      assert {t["hub"].level, t["hub"].reason} == {:yellow, :late}
      assert {t["obd"].level, t["obd"].reason} == {:yellow, :hub_silent}
      assert {t["imu"].level, t["imu"].reason} == {:red, :hub_silent}
      # The phone does not go through the hub.
      assert {t["iphone"].level, t["iphone"].reason} == {:yellow, :late}
    end

    test "sources off on purpose in the expected state are grey" do
      ages = %{"hub" => 5000, "obd" => 5000, "iphone" => 5}

      driving = judged(ages, "driving")
      assert driving["obd"].level == :red

      parked = judged(ages, "parked")
      assert {parked["obd"].level, parked["obd"].reason} == {:grey, :off}
      assert parked["hub"].level == :red

      hotel = judged(ages, "hotel")
      assert {hotel["hub"].level, hotel["hub"].reason} == {:grey, :off}
      assert {hotel["obd"].level, hotel["obd"].reason} == {:grey, :off}
      assert hotel["iphone"].level == :green
    end

    test "the band is the worst level, grey only when every tile is grey" do
      assert Health.band(Health.judge(tiles(%{}), "driving")) == :grey
      assert Health.band(Health.judge(tiles(%{"iphone" => 5}), "driving")) == :green

      assert Health.band(Health.judge(tiles(%{"iphone" => 5, "hub" => 100}), "driving")) ==
               :yellow

      assert Health.band(Health.judge(tiles(%{"hub" => 100, "obd" => 100}), "driving")) == :red
      assert Health.band(Health.judge(tiles(%{"obd" => 100}), "hotel")) == :grey
    end
  end

  describe "expected state" do
    test "is driving until the owner says otherwise, then the latest choice" do
      {owner, _} = owner_fixture()
      scope = Scope.for_user(owner)

      assert Health.expected_state() == "driving"
      assert :ok = Health.set_expected_state(scope, "parked")
      assert :ok = Health.set_expected_state(scope, "hotel")
      assert Health.expected_state() == "hotel"
    end

    test "only the owner sets it, and only to a known state" do
      {owner, _} = owner_fixture()
      {reader, _} = reader_fixture(owner, "esposa")

      assert {:error, :forbidden} = Health.set_expected_state(Scope.for_user(reader), "hotel")
      assert {:error, :invalid} = Health.set_expected_state(Scope.for_user(owner), "flying")
      assert Health.expected_state() == "driving"
    end
  end
end
