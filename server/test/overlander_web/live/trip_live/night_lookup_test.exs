defmodule OverlanderWeb.TripLive.NightLookupTest do
  # A night's searches and its lookup on OpenStreetMap on the trip page (#204),
  # through a fake Overpass API. Made-up places in open ocean only. The
  # Overpass process is shared, so these run one at a time.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.FakeOverpass
  alias Overlander.Trips

  @places [
    {1, -30.501, -20.5, %{"tourism" => "hotel", "name" => "Hotel Teste", "pets" => "yes"}},
    {2, -30.502, -20.5, %{"shop" => "supermarket", "name" => "Mercado Teste"}},
    {3, -30.51, -20.5, %{"amenity" => "veterinary", "name" => "Vet Teste", "phone" => "+00 1"}},
    {4, -30.52, -20.5, %{"amenity" => "charging_station", "operator" => "Rede Teste"}}
  ]

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-05-10]})
    for _ <- 1..2, do: {:ok, _} = Trips.add_day(scope, trip)

    for {type, name} <- [
          {"person", "Pessoa Teste A"},
          {"person", "Pessoa Teste B"},
          {"pet", "Pet"}
        ],
        do: {:ok, _} = Trips.add_traveller(scope, trip, %{type: type, name: name})

    [day, rest] = Trips.get_trip(scope, trip.id).days

    {:ok, _} =
      Trips.add_day_stop(
        scope,
        day,
        stop_attrs(%{name: "Vila Teste", coordinates: "-30.5, -20.5"})
      )

    %{scope: scope, trip: trip, day: day, rest: rest}
  end

  test "a night opens the booking sites' searches with its town, dates and travellers", %{
    conn: conn,
    trip: trip,
    day: day,
    rest: rest
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    booking = view |> element("#night-booking-#{day.id}") |> render()
    assert booking =~ "ss=Vila+Teste"
    assert booking =~ "checkin=2030-05-10&amp;checkout=2030-05-11&amp;group_adults=2"
    assert booking =~ ~s(target="_blank")

    assert view |> element("#night-airbnb-#{day.id}") |> render() =~
             "https://www.airbnb.com/s/Vila%20Teste/homes?checkin=2030-05-10&amp;checkout=2030-05-11&amp;adults=2&amp;pets=1"

    # A day with no stop and no stay says what it needs.
    assert has_element?(view, "#night-none-#{rest.id}")
    refute has_element?(view, "#night-look-up-#{rest.id}")
  end

  test "looks up a night, adds only what was ticked, and a second lookup adds nothing twice", %{
    conn: conn,
    scope: scope,
    trip: trip,
    day: day
  } do
    FakeOverpass.start!(fn _query -> FakeOverpass.places(@places) end)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#night-look-up-#{day.id}") |> render_click()
    render_async(view, 10_000)
    assert_received {:overpass_request, query, _user_agent, _at}
    assert query =~ "around:5000,-30.5,-20.5"

    assert has_element?(view, "#night-found-#{day.id}")
    assert has_element?(view, "label#found-#{day.id}-node-1", "Hotel Teste")
    assert has_element?(view, "#found-#{day.id}-node-1", "aceita pets")
    assert has_element?(view, "label#found-#{day.id}-node-3", "Veterinário: Vet Teste")
    assert has_element?(view, "label#found-#{day.id}-node-4", "Rede Teste")

    # Nothing is stored until the owner adds it; an id not found is ignored.
    assert Trips.get_trip(scope, trip.id).contacts == []

    view
    |> form("#night-found-#{day.id}")
    |> render_submit(%{"found" => ["node/1", "node/3", "node/999"]})

    trip_now = Trips.get_trip(scope, trip.id)

    assert [%{name: "Hotel Teste", supermarkets: [%{name: "Mercado Teste"}]}] =
             hd(trip_now.days).stay_candidates

    assert [%{name: "Vet Teste", category: "vet", phone: "+00 1"}] = trip_now.contacts
    assert has_element?(view, "#night-added-#{day.id}")
    assert has_element?(view, "p#found-#{day.id}-node-1")
    assert has_element?(view, "label#found-#{day.id}-node-4")

    # They show on the trip map's layers, and as candidates of the night.
    assert has_element?(view, "#trip-map-layer-vet")
    assert has_element?(view, "#trip-map-layer-supermarket")
    assert has_element?(view, "#candidates-day-#{day.id}", "Hotel Teste")

    # Run again: what is stored shows as such, and adding it again adds nothing.
    view |> element("#night-look-up-#{day.id}") |> render_click()
    render_async(view, 10_000)
    assert has_element?(view, "p#found-#{day.id}-node-3")

    view
    |> form("#night-found-#{day.id}")
    |> render_submit(%{"found" => ["node/1", "node/3"]})

    trip_now = Trips.get_trip(scope, trip.id)
    assert length(hd(trip_now.days).stay_candidates) == 1
    assert length(trip_now.contacts) == 1
  end

  test "Overpass not answering is said, and nothing is stored", %{
    conn: conn,
    scope: scope,
    trip: trip,
    day: day
  } do
    FakeOverpass.start!(fn _query -> {504, "gateway timeout"} end)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#night-look-up-#{day.id}") |> render_click()
    render_async(view, 10_000)

    assert has_element?(view, "#night-error-#{day.id}[role=alert]")
    refute has_element?(view, "#night-found-#{day.id}")
    assert Trips.get_trip(scope, trip.id).contacts == []
  end
end
