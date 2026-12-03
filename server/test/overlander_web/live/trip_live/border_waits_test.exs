defmodule OverlanderWeb.TripLive.BorderWaitsTest do
  @moduledoc """
  Border waits on the trip page (#121): each border day's expected wait with
  its reasons, the holiday calendar the owner keeps, and quieter departures.
  Made-up countries and holidays only. March 2030 starts on a Friday.
  """
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Trips

  setup :log_in_owner

  # Day 2, the border day, is Tue 12 March 2030.
  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-03-11]})
    for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
    [_, day2, _] = Trips.get_trip(scope, trip.id).days
    {:ok, day2} = Trips.update_item(scope, day2, %{is_border_day: true})
    %{scope: scope, trip: Trips.get_trip(scope, trip.id), day: day2}
  end

  defp level(view, day) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#border-wait-level-#{day.id}")
    |> LazyHTML.attribute("data-level")
  end

  defp add_holiday(view, params) do
    view |> element("#show-add-holiday") |> render_click()
    view |> form("#add-holiday", holiday: params) |> render_submit()
  end

  test "a border day shows its expected wait and why; the calendar and its countries change it",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    # Tuesday, no countries named yet: short, and the page says how to count holidays.
    assert level(view, day) == ["short"]
    assert has_element?(view, "#border-wait-no-countries-#{day.id}")

    assert has_element?(
             view,
             "#border-wait-#{day.id}",
             "calendário de feriados ainda não conferido"
           )

    assert has_element?(view, "#border-wait-rule")
    refute has_element?(view, "#border-wait-#{Enum.at(trip.days, 0).id}")

    add_holiday(view, %{
      country: "País B",
      kind: "public",
      name: "Feriado Teste",
      starts_on: "2030-03-13"
    })

    assert has_element?(view, "#holiday-list li", "País B · Feriado · Feriado Teste · 13/03/2030")
    # Not counted until the day names País B.
    assert level(view, day) == ["short"]

    view |> element("#actions-day-#{day.id} button", "Editar") |> render_click()

    view
    |> form("#edit-day-#{day.id}", day: %{leaving_country: "País A", entering_country: "País B"})
    |> render_submit()

    assert level(view, day) == ["medium"]
    refute has_element?(view, "#border-wait-no-countries-#{day.id}")
    # País A has nothing in the calendar: the card says so, in case it is a typo.
    assert has_element?(view, "#border-wait-unknown-#{day.id}", "País A")
    refute has_element?(view, "#border-wait-unknown-#{day.id}", "País B")
    assert has_element?(view, "#border-wait-#{day.id}", "País A → País B")

    assert has_element?(
             view,
             "#border-wait-reasons-#{day.id}",
             "Véspera de feriado em País B (Feriado Teste)"
           )

    view
    |> form("#holidays-checked-form", trip: %{holidays_checked_on: "2026-11-20"})
    |> render_submit()

    assert has_element?(view, "#border-wait-#{day.id}", "conferido em 20/11/2026")

    # Moving the departure a day later puts the border day on the holiday.
    {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: ~D[2030-03-12]})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert level(view, day) == ["long"]

    # The printout says it too.
    assert has_element?(view, "#itinerary-wait-#{Enum.at(trip.days, 1).id}", "Espera longa")
  end

  test "edits and removes a calendar entry", %{conn: conn, scope: scope, trip: trip} do
    {:ok, holiday} =
      Trips.add_holiday(scope, trip, %{
        country: "País A",
        kind: "school",
        name: "Férias Teste",
        starts_on: ~D[2030-03-01]
      })

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#holiday-#{holiday.id} button", "Editar") |> render_click()

    view
    |> form("#edit-holiday-#{holiday.id}", holiday: %{ends_on: "2030-02-01"})
    |> render_submit()

    assert has_element?(view, "#edit-holiday-#{holiday.id}", "não pode ser antes do início")

    view
    |> form("#edit-holiday-#{holiday.id}", holiday: %{ends_on: "2030-03-31"})
    |> render_submit()

    assert has_element?(view, "#holiday-#{holiday.id}", "01/03/2030 – 31/03/2030")

    view |> element("#holiday-#{holiday.id} button", "Remover") |> render_click()
    refute has_element?(view, "#holiday-#{holiday.id}")
    assert has_element?(view, "#holidays-none")
  end

  test "suggests the nearest quieter departures and what each moves",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    # Day 2 on Fri 15: medium. Thu 14 earlier and Sat 16 later are short.
    {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: ~D[2030-03-14]})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert level(view, day) == ["medium"]

    assert has_element?(view, "#border-wait-earlier", "1 dia antes: partida qua 13/03/2030")
    assert has_element?(view, "#border-wait-earlier-day-2", "sex 15/03")
    assert has_element?(view, "#border-wait-earlier-day-2", "qui 14/03")
    assert has_element?(view, "#border-wait-later", "1 dia depois: partida sex 15/03/2030")

    # Nothing moved on its own.
    assert Trips.get_trip(scope, trip.id).departure_date == ~D[2030-03-14]

    {:ok, _} =
      Trips.update_trip(scope, Trips.get_trip(scope, trip.id), %{departure_date: ~D[2030-03-11]})

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#border-wait-quiet")
    refute has_element?(view, "#border-wait-earlier")
  end
end
