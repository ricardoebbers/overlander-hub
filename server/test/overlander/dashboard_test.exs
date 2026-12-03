defmodule Overlander.DashboardTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.EnvelopeFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Dashboard
  alias Overlander.Telemetry
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, RoadRoute}

  # Made-up positions in open ocean.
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

  test "everyone sees the latest exact position, the trip, today and its named stops" do
    view = Dashboard.view(@now)

    assert {view.position.lat, view.position.lon} == @latest
    assert view.position.at == ~U[2026-06-10 14:55:00.000000Z]
    assert view.trip_name == "Viagem teste"
    assert view.day == %{position: 2, date: ~D[2026-06-10], title: "Dia de hoje"}

    assert [%{name: "Trecho de hoje", stops: [%{name: "Posto Teste", lat: -30.4321}]}] =
             view.legs
  end

  test "a leg's line is its road once known; until then it joins the stops", %{scope: scope} do
    [trip] = Trips.list_trips(scope)
    [leg] = Trips.day_on(trip, ~D[2026-06-10]).legs
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.9876, -20.8765"}))

    assert [%{line: [[-30.4321, -20.1234], [-30.9876, -20.8765]]}] = Dashboard.view(@now).legs

    road = [[-30.4321, -20.1234], [-30.7012, -20.5012], [-30.9876, -20.8765]]
    stops = Trips.day_on(trip, ~D[2026-06-10]).legs |> hd() |> Map.fetch!(:stops)
    Repo.update_all(Leg, set: [route: road, route_key: RoadRoute.key(stops)])

    assert [%{line: ^road}] = Dashboard.view(@now).legs
  end

  test "today is the date in the trip's time zone", %{scope: scope} do
    [trip] = Trips.list_trips(scope)
    {:ok, _} = Trips.update_trip(scope, trip, %{time_zone: "America/Sao_Paulo"})

    # 01:00 UTC on the 10th is still the 9th in São Paulo (UTC-3): day 1.
    view = Dashboard.view(~U[2026-06-10 01:00:00Z])

    assert view.zone == "America/Sao_Paulo"
    assert view.day.position == 1
    assert [%{name: "Trecho de ontem"}] = view.legs
  end

  test "cards carry no reading, are aged from now and follow the state the owner set" do
    view = Dashboard.view(@now)

    assert Enum.map(view.cards, & &1.source) == ["obd", "starlink", "bluetti", "iphone"]
    assert Enum.all?(view.cards, &is_nil(&1.reading))
    assert Enum.find(view.cards, &(&1.source == "iphone")).age_seconds == 5 * 60

    {1, _} =
      Overlander.Repo.insert_all("health_expected_states", [
        %{state: "hotel", inserted_at: ~U[2026-06-10 14:50:00Z]}
      ])

    off = for card <- Dashboard.view(@now).cards, card.reason == :off, do: card.source
    assert off == ["obd", "starlink", "bluetti"]
  end

  test "no trip in progress: no day, no route, the position still shows" do
    Repo.update_all(Overlander.Trips.Trip, set: [state: "finished"])

    view = Dashboard.view(@now)

    assert view.trip_name == nil
    assert view.day == nil
    assert view.legs == []
    assert {view.position.lat, view.position.lon} == @latest
  end
end
