defmodule OverlanderWeb.TripLiveTest do
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Trips

  setup :log_in_owner

  setup %{owner: owner} do
    %{scope: Scope.for_user(owner)}
  end

  defp day_titles(scope, trip), do: Enum.map(Trips.get_trip(scope, trip.id).days, & &1.title)

  test "readers cannot open the trip pages", %{conn: conn, owner: owner, scope: scope} do
    trip = trip_fixture(scope)
    {reader, _} = reader_fixture(owner)
    conn = log_in(recycle(conn), reader)

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/viagens")
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/viagens/#{trip.id}")
  end

  test "creates a trip and opens it", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/viagens")

    view
    |> form("#new-trip-form",
      trip: %{name: "Viagem nova", departure_date: "2026-05-10", time_zone: "Etc/UTC"}
    )
    |> render_submit()

    {path, _flash} = assert_redirect(view)
    {:ok, show, _} = live(conn, path)
    assert has_element?(show, "#trip-header", "Viagem nova")
    assert has_element?(show, "#trip-header", "Saída: 10/05/2026 (Etc/UTC)")
  end

  test "shows errors for a bad time zone", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/viagens")

    html =
      view
      |> form("#new-trip-form", trip: %{name: "X", time_zone: "Mars/Olympus"})
      |> render_submit()

    assert html =~ "não é um fuso IANA conhecido"
  end

  test "builds days, legs and stops; dates follow the departure", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    view |> element("#add-day") |> render_click()
    view |> element("#add-day") |> render_click()
    [day1, day2] = Trips.get_trip(scope, trip.id).days

    assert has_element?(view, "#day-#{day1.id}", "Dia 1 · dom 10/05")
    assert has_element?(view, "#day-#{day2.id}", "Dia 2 · seg 11/05")

    view |> element("#show-add-leg-#{day1.id}") |> render_click()
    view |> form("#add-leg-#{day1.id}", leg: %{name: "Primeiro trecho"}) |> render_submit()
    [leg] = Trips.get_trip(scope, trip.id).days |> hd() |> Map.fetch!(:legs)

    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    view
    |> form("#add-stop-#{leg.id}",
      stop: %{name: "Posto do km 10", kind: "fuel", coordinates: "-30.5, -20.25"}
    )
    |> render_submit()

    assert has_element?(view, "#leg-#{leg.id}", "Posto do km 10")
    assert has_element?(view, "#leg-#{leg.id} a[href*='mlat=-30.5']")

    view |> element("#edit-trip") |> render_click()
    view |> form("#trip-form", trip: %{departure_date: "2026-06-01"}) |> render_submit()
    assert has_element?(view, "#day-#{day2.id}", "Dia 2 · ter 02/06")
  end

  test "bad coordinates keep the form open with an error", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "x"})
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    html =
      view
      |> form("#add-stop-#{leg.id}", stop: %{name: "P", kind: "rest", coordinates: "longe"})
      |> render_submit()

    assert html =~ "use &quot;lat, lon&quot;, por exemplo"
    assert has_element?(view, "#add-stop-#{leg.id}")
  end

  test "reorders with the arrow buttons and with a drop", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    for t <- ~w(A B C), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
    [a, _b, c] = Trips.get_trip(scope, trip.id).days
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    view
    |> element("#actions-day-#{a.id} button[aria-label='Mover para baixo']")
    |> render_click()

    assert day_titles(scope, trip) == ~w(B A C)

    assert has_element?(
             view,
             "#actions-day-#{c.id} button[aria-label='Mover para baixo'][disabled]"
           )

    render_hook(view, "move", %{"type" => "day", "id" => to_string(c.id), "position" => 1})
    assert day_titles(scope, trip) == ~w(C B A)
  end

  test "edits and removes items", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    view |> element("#actions-day-#{day.id} button", "Editar") |> render_click()
    view |> form("#edit-day-#{day.id}", day: %{title: "Serra"}) |> render_submit()
    assert has_element?(view, "#day-#{day.id}", "Serra")

    view |> element("#actions-day-#{day.id} button", "Remover") |> render_click()
    refute has_element?(view, "#day-#{day.id}")
  end

  test "ignores ids from another trip", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    other = trip_fixture(scope, %{name: "Outra"})
    {:ok, foreign} = Trips.add_day(scope, other, %{title: "não mexer"})
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    render_hook(view, "delete", %{"type" => "day", "id" => to_string(foreign.id)})
    render_hook(view, "move", %{"type" => "day", "id" => to_string(foreign.id), "position" => 5})

    assert day_titles(scope, other) == ["não mexer"]
  end

  test "a late submit with no open form does nothing", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    render_hook(view, "create", %{"leg" => %{"name" => "x"}})
    render_hook(view, "save", %{"day" => %{"title" => "x"}})
    assert render(view) =~ trip.name
  end

  test "start and finish buttons follow the state", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    refute has_element?(view, "#finish-trip")
    view |> element("#start-trip") |> render_click()
    assert has_element?(view, ~s(#trip-state[data-state="in_progress"]))

    view |> element("#finish-trip") |> render_click()
    assert has_element?(view, ~s(#trip-state[data-state="finished"]))
    refute has_element?(view, "#start-trip")
    refute has_element?(view, "#finish-trip")
  end

  test "an unknown or malformed trip id goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/viagens"}}} = live(conn, ~p"/viagens/999999")
    assert {:error, {:live_redirect, %{to: "/viagens"}}} = live(conn, "/viagens/12a")
  end

  test "nothing is draggable while a form is open", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, view, _} = live(conn, ~p"/viagens/#{trip.id}")

    assert has_element?(view, ~s(#day-#{day.id}[draggable="true"]))
    view |> element("#show-add-leg-#{day.id}") |> render_click()
    assert has_element?(view, ~s(#day-#{day.id}[draggable="false"]))
  end
end
