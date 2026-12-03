defmodule OverlanderWeb.TripLive.TripMapTest do
  use OverlanderWeb.ConnCase, async: true

  import Ecto.Query
  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Repo
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, Lodging, RoadRoute, Stop}

  setup :log_in_owner

  # Made up, in open ocean: day 1 crosses a border and sleeps at a stay, day 2
  # drives on with a leg still empty, day 3 has nothing yet.
  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    {:ok, one} = Trips.add_day(scope, trip)
    {:ok, two} = Trips.add_day(scope, trip)
    {:ok, three} = Trips.add_day(scope, trip)
    {:ok, _} = Trips.update_item(scope, one, %{title: "Travessia", is_border_day: true})

    {:ok, a} = Trips.add_leg(scope, one, %{name: "Trecho A"})
    {:ok, _} = Trips.add_stop(scope, a, stop_attrs(%{name: "Ponto 1", kind: "start"}))

    {:ok, _} =
      Trips.add_stop(
        scope,
        a,
        stop_attrs(%{name: "Fronteira Teste", kind: "border", coordinates: "-31, -21"})
      )

    {:ok, _} = Trips.add_lodging(scope, one, lodging_attrs(%{coordinates: "-31.2, -21.3"}))

    {:ok, b} = Trips.add_leg(scope, two, %{name: "Trecho B"})

    {:ok, _} =
      Trips.add_stop(scope, b, stop_attrs(%{name: "Ponto 3", coordinates: "-31.5, -21.5"}))

    {:ok, _} =
      Trips.add_stop(
        scope,
        b,
        stop_attrs(%{name: "Posto Teste", kind: "fuel", coordinates: "-32, -22"})
      )

    {:ok, c} = Trips.add_leg(scope, two, %{name: "Trecho C"})

    %{scope: scope, trip: trip, days: [one, two, three], legs: [a, b, c]}
  end

  defp canvas(view, attribute) do
    view
    |> element("#trip-map-canvas")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute(attribute)
  end

  defp map_data(view), do: view |> canvas("data-map") |> hd() |> Jason.decode!()

  test "every day's stops and stay, joined in order, each day's end numbered by day", %{
    conn: conn,
    trip: trip,
    days: [one, two, three],
    legs: [a, b, _c]
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, ~s(#trip-map-canvas[phx-hook="TripMap"][phx-update="ignore"]))

    assert map_data(view) == [
             %{
               "id" => one.id,
               "n" => 1,
               "label" => "Dia 1 · dom 10/05 · Travessia",
               # Leg A, then straight from its last stop to the stay.
               "lines" => [[[-30.5, -20.25], [-31.0, -21.0]], [[-31.0, -21.0], [-31.2, -21.3]]],
               "stops" => [
                 %{
                   "at" => [-30.5, -20.25],
                   "text" => "Dia 1 · dom 10/05 · Travessia · Partida: Ponto 1",
                   "border" => false
                 },
                 %{
                   "at" => [-31.0, -21.0],
                   "text" => "Dia 1 · dom 10/05 · Travessia · Fronteira: Fronteira Teste",
                   "border" => true
                 }
               ],
               "end" => %{
                 "at" => [-31.2, -21.3],
                 "text" => "Dia 1 · dom 10/05 · Travessia · Hospedagem: Pousada Teste",
                 "stay" => true,
                 "number" => "1"
               }
             },
             %{
               "id" => two.id,
               "n" => 2,
               "label" => "Dia 2 · seg 11/05",
               # Leg B, and straight from last night's stay to its first stop.
               "lines" => [[[-31.5, -21.5], [-32.0, -22.0]], [[-31.2, -21.3], [-31.5, -21.5]]],
               "stops" => [
                 %{
                   "at" => [-31.5, -21.5],
                   "text" => "Dia 2 · seg 11/05 · Descanso: Ponto 3",
                   "border" => false
                 },
                 %{
                   "at" => [-32.0, -22.0],
                   "text" => "Dia 2 · seg 11/05 · Posto: Posto Teste",
                   "border" => false
                 }
               ],
               # No stay yet: the day ends at its last stop.
               "end" => %{
                 "at" => [-32.0, -22.0],
                 "text" => "Dia 2 · seg 11/05 · Posto: Posto Teste",
                 "stay" => false,
                 "number" => "2"
               }
             },
             %{
               "id" => three.id,
               "n" => 3,
               "label" => "Dia 3 · ter 12/05",
               "lines" => [],
               "stops" => [],
               "end" => nil
             }
           ]

    # The legend says what each marker means in words.
    assert has_element?(view, "#trip-map-legend li", "Quadrado numerado")
    assert has_element?(view, "#trip-map-legend li", "Círculo numerado")
    assert has_element?(view, "#trip-map-legend li", "Losango: passagem de fronteira")
    assert has_element?(view, "#trip-map-canvas[aria-describedby=trip-map-legend]")

    # The road arrives for leg A and the map follows without a reload.
    road = [[-30.5, -20.25], [-30.8, -20.6], [-31.0, -21.0]]
    route(a, road)
    route(b, nil)
    send(view.pid, {:routed, a.id})

    assert [%{"lines" => [^road, _join]}, %{"lines" => [[[-31.5, -21.5], [-32.0, -22.0]], _]}, _] =
             map_data(view)
  end

  test "what has no place is listed under the map, not dropped", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [_one, two, three],
    legs: [_a, _b, c]
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, "#trip-map-missing h3", "Fora do mapa")

    assert has_element?(
             view,
             "#trip-map-missing-leg-#{c.id}",
             "Dia 2 · seg 11/05 · Trecho C: ainda sem paradas"
           )

    assert has_element?(
             view,
             "#trip-map-missing-day-#{three.id}",
             "Dia 3 · ter 12/05: ainda sem parada nem hospedagem"
           )

    refute has_element?(view, "#trip-map-missing-day-#{two.id}")

    # A stop on leg C takes it off the list, and the map follows the edit.
    view |> element("#show-add-stop-#{c.id}") |> render_click()

    view
    |> form("#add-stop-#{c.id}", stop: stop_attrs(%{name: "Ponto C", coordinates: "-33, -23"}))
    |> render_submit()

    refute has_element?(view, "#trip-map-missing-leg-#{c.id}")
    assert Enum.at(map_data(view), 1)["end"]["text"] == "Dia 2 · seg 11/05 · Descanso: Ponto C"

    # Nothing left off the map: no list.
    {:ok, _} = Trips.add_lodging(scope, three, lodging_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    refute has_element?(view, "#trip-map-missing")
  end

  test "the later nights of a stay sleep there too", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [one, two, three]
  } do
    %{lodging: lodging} = scope |> Trips.get_trip(trip.id) |> Map.fetch!(:days) |> hd()
    {:ok, _} = Trips.update_item(scope, lodging, %{nights: 3})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    stay = [-31.2, -21.3]
    [first, second, third] = map_data(view)
    assert %{"at" => ^stay, "stay" => true, "number" => "1–3"} = first["end"]
    # Day 2 drives a loop from the stay and back to it; no second number on the square.
    assert %{"at" => ^stay, "stay" => true, "number" => nil} = second["end"]
    assert [stay, [-31.5, -21.5]] in second["lines"]
    assert [[-32.0, -22.0], stay] in second["lines"]
    # Day 3 rests there: on the map, not listed as missing.
    assert %{"at" => ^stay, "number" => nil} = third["end"]
    assert third["lines"] == []
    refute has_element?(view, "#trip-map-missing-day-#{three.id}")
    assert has_element?(view, "#show-on-map-#{three.id}")
    assert has_element?(view, "#show-on-map-#{one.id}")
    assert has_element?(view, "#show-on-map-#{two.id}")

    # Nights past the trip's last day are not numbered; a later check-in wins
    # over an earlier stay that still covers the day (moving days can make
    # stays share a night; the editor flags it).
    Repo.update_all(from(l in Lodging, where: l.id == ^lodging.id), set: [nights: 1])

    {:ok, _} =
      Trips.add_lodging(
        scope,
        two,
        lodging_attrs(%{name: "Hotel Teste", coordinates: "-32.2, -22.2", nights: 2})
      )

    Repo.update_all(from(l in Lodging, where: l.id == ^lodging.id), set: [nights: 5])

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    [first, second, third] = map_data(view)
    assert first["end"]["number"] == "1–3"
    assert %{"at" => [-32.2, -22.2], "number" => "2–3"} = second["end"]
    assert %{"at" => [-32.2, -22.2], "number" => nil} = third["end"]
  end

  test "picking a day in the list or on the map zooms to it", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [one, two, three]
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert canvas(view, "data-selected") == []
    assert has_element?(view, "#trip-map-all[aria-pressed=true]")
    # A day with nothing on the map has nothing to show there.
    refute has_element?(view, "#show-on-map-#{three.id}")

    view |> element("#show-on-map-#{one.id}") |> render_click()
    assert canvas(view, "data-selected") == ["#{one.id}"]
    assert has_element?(view, "#show-on-map-#{one.id}[aria-pressed=true]")
    assert has_element?(view, "#show-on-map-#{two.id}[aria-pressed=false]")
    assert has_element?(view, "#trip-map-all[aria-pressed=false]")

    # Tapping day 2 on the map (the TripMap hook).
    view |> element("#trip-map-canvas") |> render_hook("map_day", %{"id" => two.id})
    assert canvas(view, "data-selected") == ["#{two.id}"]
    assert has_element?(view, "#show-on-map-#{two.id}[aria-pressed=true]")

    # Nor is anything but an id.
    view |> element("#trip-map-canvas") |> render_hook("map_day", %{"id" => [two.id]})
    assert canvas(view, "data-selected") == []

    # Another trip's day is not one to pick.
    other = trip_fixture(scope, %{name: "Outra viagem"})
    {:ok, foreign} = Trips.add_day(scope, other)
    view |> element("#trip-map-canvas") |> render_hook("map_day", %{"id" => foreign.id})
    assert canvas(view, "data-selected") == []

    view |> element("#show-on-map-#{one.id}") |> render_click()
    view |> element("#trip-map-all") |> render_click()
    assert canvas(view, "data-selected") == []
    assert has_element?(view, "#trip-map-all[aria-pressed=true]")

    # A picked day that is removed: the whole trip again.
    view |> element("#show-on-map-#{two.id}") |> render_click()
    view |> element("#actions-day-#{two.id} button", "Remover") |> render_click()
    assert canvas(view, "data-selected") == []
    assert has_element?(view, "#trip-map-all[aria-pressed=true]")

    # So is one that loses everything on the map, and it stays unpicked after.
    [one_now | _] = Trips.get_trip(scope, trip.id).days
    view |> element("#show-on-map-#{one.id}") |> render_click()
    view |> element("#actions-lodging-#{one_now.lodging.id} button", "Remover") |> render_click()

    for leg <- one_now.legs,
        do: view |> element("#actions-leg-#{leg.id} button", "Remover") |> render_click()

    assert canvas(view, "data-selected") == []
    refute has_element?(view, "#show-on-map-#{one.id}")
    {:ok, _} = Trips.add_lodging(scope, one_now, lodging_attrs())
    view |> element("#trip-map-all") |> render_click()
    assert canvas(view, "data-selected") == []
  end

  test "a trip without days has no map", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope, %{name: "Viagem vazia"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    refute has_element?(view, "#trip-map")
  end

  # Stands for Overlander.Trips.RouteLeg storing what OSRM answered.
  defp route(leg, line) do
    stops = Repo.all(from s in Stop, where: s.leg_id == ^leg.id, order_by: s.position)

    Repo.update_all(from(l in Leg, where: l.id == ^leg.id),
      set: [route: line, route_key: RoadRoute.key(stops)]
    )
  end
end
