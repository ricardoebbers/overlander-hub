defmodule OverlanderWeb.TripLive.RoadsTest do
  @moduledoc "The roads of each day on the trip page (#122). Made-up roads and example.com sources only."
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Trips

  setup :log_in_owner

  # Day 2 is tomorrow (the trip's zone is UTC, as the page's "today").
  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: Date.utc_today()})
    for _ <- 1..2, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, trip: Trips.get_trip(scope, trip.id)}
  end

  defp add(view, day, params) do
    view |> element("#show-add-road-#{day.id}") |> render_click()
    view |> form("#add-road-#{day.id}", road: params) |> render_submit()
  end

  defp road_ids(view, day) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#road-list-#{day.id} > li")
    |> LazyHTML.attribute("id")
  end

  defp road(scope, trip, name) do
    trip = Trips.get_trip(scope, trip.id)
    Enum.find(Enum.flat_map(trip.days, & &1.roads), &(&1.name == name))
  end

  test "adds, edits, reorders and removes a day's roads; the day shows its worst state",
       %{conn: conn, scope: scope, trip: trip} do
    [day1, _] = trip.days
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    refute has_element?(view, "#roads-#{day1.id}")

    # A new road is checked today and has no recent data until the owner says.
    view |> element("#show-add-road-#{day1.id}") |> render_click()
    assert has_element?(view, "#add-road-#{day1.id} option[value=no_recent_data][selected]")

    assert has_element?(
             view,
             "#add-road-#{day1.id} input[name='road[checked_on]'][value='#{Date.utc_today()}']"
           )

    view
    |> form("#add-road-#{day1.id}",
      road: %{
        name: "Rodovia Teste 1",
        state: "attention",
        distance_km: "182.5",
        dual_carriageway_pct: "60",
        toll: "2 praças",
        operator: "Concessionária Teste",
        surface: "asfalto",
        notes: "Obras perto do km 10.",
        sources: "https://example.com/rodovia-teste-1\nhttps://estradas.example.com/boletim"
      }
    )
    |> render_submit()

    one = road(scope, trip, "Rodovia Teste 1")
    assert has_element?(view, "#road-#{one.id}[data-state=attention]", "Atenção")

    assert has_element?(
             view,
             "#road-#{one.id}",
             "183 km · 60% em pista dupla · pedágio: 2 praças · Concessionária Teste · asfalto"
           )

    assert has_element?(view, "#road-#{one.id}", "Obras perto do km 10.")
    assert has_element?(view, "#road-#{one.id} a[href='https://example.com/rodovia-teste-1']")

    assert has_element?(
             view,
             "#road-#{one.id} a[aria-label='Fonte 2 de Rodovia Teste 1']",
             "estradas.example.com"
           )

    refute has_element?(view, "#road-check-again-#{one.id}")
    assert has_element?(view, "#day-roads-state-#{day1.id}", "Estradas: atenção")

    add(view, day1, %{name: "Rodovia Teste 2", state: "risk"})
    two = road(scope, trip, "Rodovia Teste 2")
    assert has_element?(view, "#day-roads-state-#{day1.id}", "Estradas: risco")
    assert road_ids(view, day1) == ["road-#{one.id}", "road-#{two.id}"]

    view
    |> element("#actions-road-#{two.id} button[aria-label='Mover para cima']")
    |> render_click()

    assert road_ids(view, day1) == ["road-#{two.id}", "road-#{one.id}"]

    # Editing shows the links one per line, and a bad one is refused in the form.
    view |> element("#actions-road-#{one.id} button", "Editar") |> render_click()

    assert view |> element("#edit-road-#{one.id} textarea[name='road[sources]']") |> render() =~
             "https://example.com/rodovia-teste-1\nhttps://estradas.example.com/boletim"

    html =
      view
      |> form("#edit-road-#{one.id}", road: %{sources: "javascript:alert(1)"})
      |> render_submit()

    assert html =~ "deve ser um link"
    assert road(scope, trip, "Rodovia Teste 1").sources != []

    view
    |> form("#edit-road-#{one.id}", road: %{state: "fine", sources: ""})
    |> render_submit()

    assert %{state: "fine", sources: []} = road(scope, trip, "Rodovia Teste 1")
    refute has_element?(view, "#road-#{one.id} a[href^=https]")

    view |> element("#actions-road-#{two.id} button", "Remover") |> render_click()
    assert road_ids(view, day1) == ["road-#{one.id}"]
    assert has_element?(view, "#day-roads-state-#{day1.id}", "Estradas: boas")
  end

  test "an old road is flagged \"check again\", with a reminder the day before its day",
       %{conn: conn, scope: scope, trip: trip} do
    [day1, day2] = trip.days
    old = Date.to_iso8601(Date.add(Date.utc_today(), -45))

    {:ok, old_road} =
      Trips.add_road(scope, day2, %{name: "Rodovia Teste 3", state: "fine", checked_on: old})

    {:ok, never} =
      Trips.add_road(scope, day2, %{name: "Rodovia Teste 4", state: "no_recent_data"})

    {:ok, _} =
      Trips.add_road(scope, day1, %{name: "Rodovia Teste 5", state: "fine", checked_on: old})

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(
             view,
             "#road-check-again-#{old_road.id}",
             "Conferir de novo: mais de 30 dias"
           )

    assert has_element?(view, "#road-#{never.id}", "nunca conferida")
    # Never checked: no age to name.
    assert has_element?(view, "#road-check-again-#{never.id}", "Conferir")
    refute has_element?(view, "#road-check-again-#{never.id}", "mais de")
    assert has_element?(view, "#day-roads-state-#{day2.id}", "Estradas: sem dados recentes")

    # Day 2 is tomorrow; day 1 (today) gets no reminder of its own.
    assert has_element?(view, "#road-reminder a[href='#day-#{day2.id}']", "Amanhã é Dia 2")
    assert has_element?(view, "#road-reminder", "2 estradas para conferir de novo")

    # A longer limit: the checked road counts again; the one never checked does not.
    view |> element("#edit-trip") |> render_click()
    view |> form("#trip-form", trip: %{road_check_days: "60"}) |> render_submit()

    refute has_element?(view, "#road-check-again-#{old_road.id}")

    assert has_element?(view, "#road-check-again-#{never.id}")

    assert has_element?(view, "#road-reminder", "1 estrada para conferir de novo")
  end

  test "the printout lists each day's roads", %{conn: conn, scope: scope, trip: trip} do
    [day1, _] = trip.days

    {:ok, _} =
      Trips.add_road(scope, day1, %{
        name: "Rodovia Teste 1",
        state: "risk",
        distance_km: 40,
        notes: "Buracos",
        sources: ["https://example.com/r1"],
        checked_on: Date.to_iso8601(Date.utc_today())
      })

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, "#itinerary-roads-#{day1.id}", "Estradas: risco")

    assert has_element?(
             view,
             "#itinerary-roads-#{day1.id} li",
             "Rodovia Teste 1 · Risco · 40 km · conferida em"
           )

    assert has_element?(view, "#itinerary-roads-#{day1.id}", "Buracos")
    assert has_element?(view, "#itinerary-roads-#{day1.id}", "https://example.com/r1")
    refute has_element?(view, "#itinerary-roads-#{day1.id}", "Conferir de novo")
  end
end
