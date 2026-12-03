defmodule Overlander.DashboardTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.EnvelopeFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts
  alias Overlander.Accounts.Scope
  alias Overlander.Dashboard
  alias Overlander.Telemetry
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, RoadRoute}

  # Made-up positions in open ocean, each in its own city-level cell.
  @yesterday {-32.3456, -22.4567}
  @earlier {-31.2345, -21.6789}
  @latest {-30.5123, -20.2468}
  @now ~U[2026-06-10 15:00:00Z]

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)

    trip = trip_fixture(scope, %{departure_date: ~D[2026-06-09], time_zone: "Etc/UTC"})
    {:ok, day1} = Trips.add_day(scope, trip, %{title: "Dia de ontem"})
    {:ok, day2} = Trips.add_day(scope, trip, %{title: "Dia de hoje"})
    {:ok, leg1} = Trips.add_leg(scope, day1, %{name: "Trecho de ontem"})

    {:ok, _} =
      Trips.add_stop(
        scope,
        leg1,
        stop_attrs(%{name: "Parada de ontem", coordinates: "-33.4321, -23.1234"})
      )

    {:ok, leg2} = Trips.add_leg(scope, day2, %{name: "Trecho de hoje"})

    {:ok, _} =
      Trips.add_stop(
        scope,
        leg2,
        stop_attrs(%{name: "Posto Teste", kind: "fuel", coordinates: "-30.4321, -20.1234"})
      )

    {:ok, _} = Trips.start_trip(scope, trip, ~U[2026-06-09 08:00:00Z])

    phone(@yesterday, ~U[2026-06-09 22:00:00Z])
    phone(@earlier, ~U[2026-06-10 14:20:00Z])
    phone(@latest, ~U[2026-06-10 14:55:00Z])

    %{owner: owner, scope: scope}
  end

  defp phone({lat, lon}, ts) do
    {:ok, :inserted, _} =
      Telemetry.ingest(
        envelope(%{
          "source" => "iphone",
          "device" => "iphone",
          "type" => "iphone.location",
          "ts" => DateTime.to_iso8601(ts),
          "data" => %{"lat" => lat, "lon" => lon, "battery_pct" => 80}
        })
      )
  end

  defp reader(owner, profile) do
    {reader, _} = reader_fixture(owner, "custom")
    {:ok, reader} = Accounts.update_profile(Scope.for_user(owner), reader, profile)
    Scope.for_user(reader)
  end

  test "the owner sees the exact, live position and today's named stops", %{scope: scope} do
    view = Dashboard.view(scope, @now)

    assert {view.precision, view.delay, view.as_of} == {"exact", "live", @now}
    assert {view.position.lat, view.position.lon} == @latest
    assert view.trip_name == "Viagem teste"
    assert view.day == %{position: 2, date: ~D[2026-06-10], title: "Dia de hoje"}

    assert [%{name: "Trecho de hoje", stops: [%{name: "Posto Teste", lat: -30.4321}]}] =
             view.legs
  end

  test "a city-level, live reader gets the latest position and the stops only as grid cells",
       %{owner: owner} do
    view =
      Dashboard.view(reader(owner, %{location_precision: "city", location_delay: "live"}), @now)

    assert view.position.lat == -30.55
    assert view.position.lon == -20.25
    assert [%{name: "Trecho de hoje", stops: [stop]}] = view.legs
    assert stop == %{name: nil, lat: -30.45, lon: -20.15}
    refute_exact(view)
  end

  test "everyone gets a leg's road once it is known, unsnapped; until then the snapped stops",
       %{owner: owner, scope: scope} do
    [trip] = Trips.list_trips(scope)
    [leg] = Trips.day_on(trip, ~D[2026-06-10]).legs
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.9876, -20.8765"}))
    city = reader(owner, %{location_precision: "city", location_delay: "live"})

    assert [%{line: [[-30.45, -20.15], [-30.95, -20.85]]}] = Dashboard.view(city, @now).legs

    road = [[-30.4321, -20.1234], [-30.7012, -20.5012], [-30.9876, -20.8765]]
    stops = Trips.day_on(trip, ~D[2026-06-10]).legs |> hd() |> Map.fetch!(:stops)

    Repo.update_all(Leg, set: [route: road, route_key: RoadRoute.key(stops)])

    for viewer <- [scope, city] do
      assert [%{line: ^road}] = Dashboard.view(viewer, @now).legs
    end

    assert [%{stops: [%{name: nil, lat: -30.45}, _]}] = Dashboard.view(city, @now).legs
  end

  test "an exact reader 30 min behind gets the position from before then, not the latest",
       %{owner: owner} do
    view =
      Dashboard.view(reader(owner, %{location_precision: "exact", location_delay: "30min"}), @now)

    assert view.as_of == ~U[2026-06-10 14:30:00Z]
    assert {view.position.lat, view.position.lon} == @earlier
    assert view.position.at == ~U[2026-06-10 14:20:00.000000Z]
  end

  test "an end-of-day reader sees yesterday's last position and yesterday's route", %{
    owner: owner
  } do
    view =
      Dashboard.view(
        reader(owner, %{location_precision: "city", location_delay: "end_of_day"}),
        @now
      )

    assert DateTime.compare(view.as_of, ~U[2026-06-10 00:00:00Z]) == :lt
    assert DateTime.compare(view.as_of, ~U[2026-06-09 23:59:59Z]) == :gt
    assert view.position.lat == -32.35
    assert view.position.lon == -22.45
    assert view.day.position == 1
    assert [%{name: "Trecho de ontem", stops: [%{name: nil}]}] = view.legs
    refute inspect(view) =~ "-31.2"
    refute inspect(view) =~ "-30.5"
  end

  test "the end of the day follows the trip's time zone", %{owner: owner, scope: scope} do
    [trip] = Trips.list_trips(scope)
    {:ok, _} = Trips.update_trip(scope, trip, %{time_zone: "America/Sao_Paulo"})
    delayed = reader(owner, %{location_precision: "exact", location_delay: "end_of_day"})

    # 01:00 UTC on the 10th is still the 9th in São Paulo (UTC-3), so the
    # view stops at the end of the 8th there: before the trip's first day
    # and before any reading.
    view = Dashboard.view(delayed, ~U[2026-06-10 01:00:00Z])

    assert view.as_of == ~U[2026-06-09 02:59:59.999999Z]
    assert view.day == nil
    assert view.position == nil
  end

  test "the end of the day follows the zone today's day starts in", %{owner: owner, scope: scope} do
    [trip] = Trips.list_trips(scope)

    {:ok, _} =
      Trips.update_item(scope, Trips.day_on(trip, ~D[2026-06-10]), %{time_zone: "Asia/Tokyo"})

    delayed = reader(owner, %{location_precision: "exact", location_delay: "end_of_day"})

    # 14:00 UTC is 23:00 on the 10th in Tokyo (UTC+9): the view stops at the
    # end of the 9th there, which is day 1.
    view = Dashboard.view(delayed, ~U[2026-06-10 14:00:00Z])

    assert view.as_of == ~U[2026-06-09 14:59:59.999999Z]
    assert view.zone == "Asia/Tokyo"
    assert view.day.position == 1
  end

  test "cards carry no reading, so no coordinates; they are aged from now", %{owner: owner} do
    view =
      Dashboard.view(reader(owner, %{location_precision: "city", location_delay: "30min"}), @now)

    assert Enum.map(view.cards, & &1.source) == ["obd", "starlink", "bluetti", "iphone"]
    assert Enum.all?(view.cards, &is_nil(&1.reading))
    phone_card = Enum.find(view.cards, &(&1.source == "iphone"))
    assert phone_card.age_seconds == 40 * 60
    refute_exact(view)
  end

  test "a delayed reader's cards follow the state the owner had set by then", %{
    owner: owner,
    scope: scope
  } do
    # The owner says "at the hotel" 10 minutes before now.
    {1, _} =
      Overlander.Repo.insert_all("health_expected_states", [
        %{state: "hotel", inserted_at: ~U[2026-06-10 14:50:00Z]}
      ])

    off = fn view -> for card <- view.cards, card.reason == :off, do: card.source end

    assert off.(Dashboard.view(scope, @now)) == ["obd", "starlink", "bluetti"]

    delayed = reader(owner, %{location_precision: "exact", location_delay: "30min"})
    assert off.(Dashboard.view(delayed, @now)) == []
  end

  test "a delayed reader does not see a trip that started after their view", %{
    owner: owner,
    scope: scope
  } do
    later = trip_fixture(scope, %{name: "Viagem nova", time_zone: "Etc/UTC"})
    {:ok, _} = Trips.start_trip(scope, later, DateTime.add(@now, -10, :minute))

    assert Dashboard.view(scope, @now).trip_name == "Viagem nova"

    delayed = reader(owner, %{location_precision: "exact", location_delay: "30min"})
    assert Dashboard.view(delayed, @now).trip_name == "Viagem teste"
  end

  test "no trip in progress: no day, no route, the position still shows", %{owner: owner} do
    Repo.update_all(Overlander.Trips.Trip, set: [state: "finished"])

    view =
      Dashboard.view(reader(owner, %{location_precision: "city", location_delay: "live"}), @now)

    assert view.trip_name == nil
    assert view.day == nil
    assert view.legs == []
    assert view.position.lat == -30.55
  end

  test "coarsen/2 snaps to the centre of a 0.1° cell, within the globe" do
    assert Dashboard.coarsen(-30.5123, -20.2468) == %{lat: -30.55, lon: -20.25}
    assert Dashboard.coarsen(0, 0) == %{lat: 0.05, lon: 0.05}
    assert Dashboard.coarsen(90, 180) == %{lat: 89.95, lon: 179.95}
    assert Dashboard.coarsen(-90, -180) == %{lat: -89.95, lon: -179.95}
  end

  # Neither exact coordinate of any made-up point, nor the stop's, anywhere in the view.
  defp refute_exact(view) do
    text = inspect(view, limit: :infinity)

    for value <- ["30.5123", "20.2468", "31.2345", "21.6789", "32.3456", "22.4567", "30.4321"] do
      refute text =~ value
    end
  end
end
