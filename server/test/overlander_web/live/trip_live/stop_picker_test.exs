defmodule OverlanderWeb.TripLive.StopPickerTest do
  # Not async: the fake Nominatim changes shared config.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.FakeNominatim
  alias Overlander.Repo
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, RoadRoute}

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho"})
    %{scope: scope, trip: trip, leg: leg}
  end

  defp search(view, picker, query) do
    view |> form("##{picker}-search", q: query) |> render_submit()
    # Searches wait their turn (one request per second).
    render_async(view, 2_000)
  end

  test "the add form gets a map tied to its coordinates field", %{
    conn: conn,
    trip: trip,
    leg: leg
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    assert has_element?(
             view,
             ~s(#picker-add-#{leg.id}-map[phx-hook="StopMap"][phx-update="ignore"]) <>
               ~s([data-form="add-stop-#{leg.id}"][data-field="stop[coordinates]"])
           )

    view |> element("#add-stop-#{leg.id} button", "Cancelar") |> render_click()
    refute has_element?(view, "#picker-add-#{leg.id}")
  end

  defp route_data(view, map) do
    view
    |> element(map)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("data-route")
    |> hd()
    |> Jason.decode!()
  end

  test "the maps draw the leg's route: straight between the stops, then along the road",
       %{conn: conn, scope: scope, trip: trip, leg: leg} do
    {:ok, a} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.5, -20.25"}))
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-31, -21"}))
    stops = [[-30.5, -20.25], [-31.0, -21.0]]

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    assert route_data(view, "#picker-add-#{leg.id}-map") == %{
             "stops" => stops,
             "lines" => [stops]
           }

    # The road arrives (Overlander.Trips.RouteLeg) for the stops the leg has.
    road = [[-30.5, -20.25], [-30.8, -20.4], [-31.0, -21.0]]
    leg = Repo.preload(leg, :stops, force: true)
    Repo.update_all(Leg, set: [route: road, route_key: RoadRoute.key(leg.stops)])

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#actions-stop-#{a.id} button", "Editar") |> render_click()
    assert route_data(view, "#picker-edit-#{a.id}-map") == %{"stops" => stops, "lines" => [road]}

    view |> element("#show-add-lodging-#{leg.day_id}") |> render_click()

    assert route_data(view, "#picker-add-lodging-#{leg.day_id}-map") ==
             %{"stops" => stops, "lines" => [road]}
  end

  test "search results place the stop on the map; typed coordinates still save",
       %{conn: conn, scope: scope, trip: trip, leg: leg} do
    FakeNominatim.start!(fn _ ->
      {200, Jason.encode!([FakeNominatim.place("Ilha Teste, Oceano", "-30.5", "-20.25")])}
    end)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-add-stop-#{leg.id}") |> render_click()
    search(view, "picker-add-#{leg.id}", "ilha do formulário")

    result = element(view, "#picker-add-#{leg.id}-places button", "Ilha Teste, Oceano")
    assert render(result) =~ "stop-map:pick"
    assert render(result) =~ "#picker-add-#{leg.id}-map"
    assert render(result) =~ "-30.5"
    assert_received {:nominatim_request, "ilha do formulário", _, _}

    # The map hook writes the chosen point into the field; the server sees only the text.
    view
    |> form("#add-stop-#{leg.id}",
      stop: stop_attrs(%{name: "Ilha", coordinates: "-30.5, -20.25"})
    )
    |> render_submit()

    assert [%{name: "Ilha", lat: -30.5, lon: -20.25}] =
             Trips.get_trip(scope, trip.id).days
             |> hd()
             |> Map.fetch!(:legs)
             |> hd()
             |> Map.fetch!(:stops)
  end

  test "says when nothing was found, the query is too short or the search failed",
       %{conn: conn, trip: trip, leg: leg} do
    FakeNominatim.start!(fn
      "lugar nenhum" -> {200, "[]"}
      _ -> {500, ""}
    end)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-add-stop-#{leg.id}") |> render_click()
    picker = "picker-add-#{leg.id}"

    search(view, picker, "lugar nenhum")
    assert has_element?(view, "##{picker}-status", "Nenhum lugar encontrado")
    refute has_element?(view, "##{picker}-places")

    search(view, picker, "ab")
    assert has_element?(view, "##{picker}-status", "Digite pelo menos 3 caracteres")

    # A forged event with something other than text is an empty query, not a crash.
    view |> element("##{picker}-search") |> render_submit(%{"q" => %{"x" => "lugar"}})
    render_async(view, 2_000)
    assert has_element?(view, "##{picker}-status", "Digite pelo menos 3 caracteres")

    search(view, picker, "servidor fora do ar")
    assert has_element?(view, "##{picker}-status", "A busca está indisponível")
  end

  test "the edit form gets its own map", %{conn: conn, scope: scope, trip: trip, leg: leg} do
    {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#actions-stop-#{stop.id} button", "Editar") |> render_click()

    assert has_element?(
             view,
             ~s(#picker-edit-#{stop.id}-map[data-form="edit-stop-#{stop.id}"])
           )

    assert has_element?(view, ~s(#edit-stop-#{stop.id} input[value="-30.5, -20.25"]))
  end
end
