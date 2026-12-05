defmodule OverlanderWeb.TripLive.PlanTest do
  # Planning a trip from an origin and a destination on /trips/plan (#203). The
  # road and its towns are made up, in open ocean (`Overlander.PlanFixtures`).
  use OverlanderWeb.ConnCase, async: true

  import Overlander.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.{FakeOsrm, FakeOverpass, PlanFixtures}
  alias Overlander.Trips

  setup :log_in_owner

  setup %{owner: owner} do
    PlanFixtures.start_services!()
    %{scope: Scope.for_user(owner)}
  end

  defp place(view, key, name, coordinates) do
    view |> element("#plan-point-#{key} button[phx-click=edit_point]") |> render_click()
    assert has_element?(view, "#plan-picker-#{key}-map")

    view
    |> form("#plan-point-form", overnight_place: %{name: name, coordinates: coordinates})
    |> render_submit()
  end

  defp plan(view, attrs \\ %{}) do
    view
    |> form("#plan-form",
      plan:
        Map.merge(
          %{
            name: "Viagem planejada",
            departure_date: "2030-03-20",
            time_zone: "Etc/UTC",
            min_lodgings: "3",
            limits: %{
              # Hours and minutes, as the owner types them (#232), and plain minutes.
              max_drive_minutes: "6:10",
              break_minutes: "1h",
              daylight_minutes: "60",
              start: "time",
              start_time: "08:00"
            }
          },
          attrs
        )
    )
    |> render_submit()
  end

  # The queries the fake Overpass received so far, oldest first.
  defp overpass_queries do
    receive do
      {:overpass_request, query, _, _} -> [query | overpass_queries()]
    after
      0 -> []
    end
  end

  # The coordinates and query of each request the fake OSRM received so far.
  defp osrm_requests do
    receive do
      {:osrm_request, coordinates, query, _, _} -> [{coordinates, query} | osrm_requests()]
    after
      0 -> []
    end
  end

  defp ready(view) do
    place(view, "origin", "Porto Teste", "-30.0, -20.0")
    place(view, "destination", "Cais Teste", "-30.0, -26.0")
    view
  end

  test "the trip list leads to the planner", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/trips")

    assert {:ok, _plan, _} =
             view |> element("#plan-trip-link") |> render_click() |> follow_redirect(conn)
  end

  test "the owner plans, forces and drops a town, and saves; nothing is stored before", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, _} = live(conn, ~p"/trips/plan")

    # The points first.
    plan(view)
    assert has_element?(view, "#plan-form", "Marque a origem e o destino primeiro.")
    refute_received {:osrm_request, _, _, _, _}

    ready(view)
    assert has_element?(view, "#plan-point-origin-name", "Porto Teste")

    # A via point, placed and taken away again.
    view |> element("#plan-add-via") |> render_click()

    view
    |> form("#plan-point-form",
      overnight_place: %{name: "Ponto Teste", coordinates: "-30.0, -23.0"}
    )
    |> render_submit()

    assert has_element?(view, "#plan-point-via-1-name", "Ponto Teste")
    view |> element("#plan-point-via-1 button[phx-click=remove_via]") |> render_click()
    refute has_element?(view, "#plan-point-via-1")

    plan(view)
    assert has_element?(view, "#plan-progress")
    render_async(view, 10_000)
    limit = &~s(#plan-form input[name="plan[limits][#{&1}]"])
    assert has_element?(view, limit.("max_drive_minutes") <> ~s([value="6:10"]))
    assert has_element?(view, limit.("break_minutes") <> ~s([value="1h"]))

    # The better road, its share of good roads, and two days with a night in C.
    assert has_element?(view, "#plan-road-figures", "600 km")
    assert has_element?(view, "#plan-road-figures", "67%")
    assert has_element?(view, "#plan-road-choice", "1 h 00 min")
    assert has_element?(view, "#split-day-1", "Porto Teste → Vila Teste C")
    assert has_element?(view, "#split-day-2", "Vila Teste C → Cais Teste")
    # 300 km of road and the 2 km (3 min) between it and C (#210).
    assert has_element?(view, "#split-figures-1", "6 h 03 min")
    assert has_element?(view, "#split-figures-1", "302 km")
    assert has_element?(view, "#split-note-1", "100%")
    assert has_element?(view, "#split-note-2", "33%")
    # And how much runs on dual carriageways, from OpenStreetMap (#208): from
    # C on, so 8% of the first day's road and all of the second's.
    assert has_element?(
             view,
             "#plan-road-dual",
             "54% em pista dupla, segundo o OpenStreetMap"
           )

    assert has_element?(view, "#split-note-1", "8% em pista dupla, segundo o OpenStreetMap")
    assert has_element?(view, "#split-note-2", "100% em pista dupla")
    assert has_element?(view, "#plan-road", "Ela não escolhe a estrada.")
    assert has_element?(view, "#trip-map-canvas")
    assert has_element?(view, "#plan-town-state-103", "Noite do dia 1")
    assert has_element?(view, "#plan-town-state-102", "Poucas hospedagens")
    assert_received {:osrm_request, _, %{"alternatives" => "3"}, _, _}
    assert_received {:osrm_request, _, %{"annotations" => "distance,duration"}, _, _}

    # Forcing B and dropping D: three days, and nothing asked again.
    view |> element("#plan-town-102 button[phx-click=force]") |> render_click()
    assert has_element?(view, "#split-day-1", "Porto Teste → Vila Teste B")
    assert has_element?(view, "#split-day-3")
    assert has_element?(view, "#plan-town-state-102", "Noite do dia 1")

    view |> element("#plan-town-104 button[phx-click=drop]") |> render_click()
    assert has_element?(view, "#plan-town-state-104", "Deixada de fora por você")
    assert has_element?(view, "#split-day-2", "Vila Teste B → Vila Teste C")
    assert has_element?(view, "#split-day-3", "Vila Teste C → Cais Teste")

    # A limit changed: planned again here, still without asking.
    plan(view, %{min_lodgings: "4"})
    assert has_element?(view, "#split-day-3", "Vila Teste C → Cais Teste")
    refute_received {:osrm_request, _, _, _, _}
    assert Trips.list_trips(scope) == []

    view |> element("#plan-save-button") |> render_click()
    {path, flash} = assert_redirect(view)
    assert flash["info"] == "Viagem planejada e salva."
    [trip] = Trips.list_trips(scope)
    assert path == "/trips/#{trip.id}"

    trip = Trips.get_trip(scope, trip.id)
    assert trip.name == "Viagem planejada"

    assert Enum.map(trip.overnight_places, &{&1.name, &1.must_stop}) == [
             {"Porto Teste", false},
             {"Vila Teste B", true},
             {"Vila Teste C", false},
             {"Cais Teste", false}
           ]

    assert for(day <- trip.days, leg <- day.legs, do: leg.name) == [
             "Porto Teste → Vila Teste B",
             "Vila Teste B → Vila Teste C",
             "Vila Teste C → Cais Teste"
           ]
  end

  test "a service that does not answer is named, nothing is saved, and planning again works", %{
    conn: conn,
    scope: scope
  } do
    FakeOsrm.start!(fn _ -> {503, "busy"} end)
    {:ok, view, _} = live(conn, ~p"/trips/plan")
    view |> ready() |> plan()
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "OSRM")
    # Not reached has its own icon (#230).
    assert has_element?(view, "#plan-failed .hero-signal-slash-mini")
    refute has_element?(view, "#plan-proposal")

    # The road comes; the towns do not.
    FakeOsrm.start!(fn _ ->
      FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()])
    end)

    FakeOverpass.start!(fn _ -> {504, "timeout"} end)
    view |> element("#plan-retry") |> render_click()
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "Overpass")
    assert has_element?(view, "#plan-failed .hero-signal-slash-mini")
    refute has_element?(view, "#plan-proposal")

    # The towns come; the dual carriageways do not (#208).
    FakeOverpass.start!(fn query ->
      if query =~ "highway", do: {504, "timeout"}, else: PlanFixtures.overpass(query)
    end)

    view |> element("#plan-retry") |> render_click()
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "quanto da estrada tem pista dupla")
    refute has_element?(view, "#plan-proposal")

    FakeOverpass.start!(&PlanFixtures.overpass/1)
    view |> element("#plan-retry") |> render_click()
    render_async(view, 10_000)
    refute has_element?(view, "#plan-failed")
    assert has_element?(view, "#split-day-2")
    assert Trips.list_trips(scope) == []

    # No road at all: nothing to try again.
    FakeOsrm.start!(fn _ -> {400, ~s({"code":"NoRoute"})} end)
    place(view, "destination", "Cais Teste", "-30.0, -26.5")
    plan(view)
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "OSRM")
    assert has_element?(view, "#plan-failed .hero-x-circle-mini")
    refute has_element?(view, "#plan-retry")
  end

  test "where no town fits a day, the villages there are asked for and shown like towns (#209)",
       %{conn: conn} do
    # The villages do not come at first.
    FakeOverpass.start!(fn query ->
      if query =~ "village", do: {504, "timeout"}, else: PlanFixtures.overpass(query)
    end)

    {:ok, view, _} = live(conn, ~p"/trips/plan")
    # Only D has 6 lodgings, 8 hours from the origin.
    view |> ready() |> plan(%{min_lodgings: "6"})
    # The road and the towns, then the villages.
    render_async(view, 10_000)
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "os povoados onde nenhuma cidade cabe num dia")
    # The road and the drives into the towns.
    assert [{_, %{"alternatives" => "3"}}, {_, %{"annotations" => _}}] = osrm_requests()

    # The plan that does not fit stays, with its towns to choose from: C
    # forced as a night fits without the villages.
    assert has_element?(view, "#split-no-fit")
    refute has_element?(view, "#plan-save-button")
    view |> element("#plan-town-103 button[phx-click=force]") |> render_click()
    refute has_element?(view, "#plan-failed")
    assert has_element?(view, "#split-day-1", "Porto Teste → Vila Teste C")

    # Back to the rule: the villages are asked for again, and fail again.
    view |> element("#plan-town-103 button[phx-click=reset]") |> render_click()
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "os povoados")

    # Tried again: only the villages (the drives into them, their lodgings)
    # are asked for, not the road or the towns.
    FakeOverpass.start!(&PlanFixtures.overpass/1)
    _ = overpass_queries()
    view |> element("#plan-retry") |> render_click()
    render_async(view, 10_000)
    refute has_element?(view, "#plan-failed")

    assert osrm_requests() == [
             {"-23.0,-30.0;-23.0,-30.02",
              %{"annotations" => "distance,duration", "bearings" => "270,90;"}}
           ]

    assert [villages, lodgings] = overpass_queries()
    assert villages =~ "village"
    assert lodgings =~ "out count"

    assert has_element?(view, "#split-day-1", "Porto Teste → Aldeia Teste")
    assert has_element?(view, "#split-day-2", "Aldeia Teste → Cais Teste")
    assert has_element?(view, "#plan-town-201", "(povoado)")
    assert has_element?(view, "#plan-town-201", "8 hospedagens")
    assert has_element?(view, "#plan-town-state-201", "Noite do dia 1")
    # Only along that stretch: not the village past D.
    refute has_element?(view, "#plan-town-202")
    assert has_element?(view, "#plan-save-button")
  end

  test "OSRM not answering for the drives into the villages is named, the plan stays (#210)",
       %{conn: conn} do
    FakeOsrm.start!(
      fn _ -> FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()]) end,
      fn coordinates ->
        if coordinates =~ "-30.02",
          do: {503, "busy"},
          else: FakeOsrm.table(coordinates, fn _, _ -> {2_000, 180} end)
      end
    )

    {:ok, view, _} = live(conn, ~p"/trips/plan")
    view |> ready() |> plan(%{min_lodgings: "6"})
    render_async(view, 10_000)
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "o trajeto até os povoados")
    assert has_element?(view, "#split-no-fit")

    FakeOsrm.start!(fn _ ->
      FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()])
    end)

    view |> element("#plan-retry") |> render_click()
    render_async(view, 10_000)
    refute has_element?(view, "#plan-failed")
    assert has_element?(view, "#split-day-1", "Porto Teste → Aldeia Teste")
  end

  test "only the plan for what the page shows is offered and saved", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(conn, ~p"/trips/plan")
    view |> ready() |> plan()
    render_async(view, 10_000)
    assert has_element?(view, "#plan-save-button")
    assert_received {:osrm_request, _, _, _, _}

    # The destination moved: the old plan goes and cannot be saved or changed.
    place(view, "destination", "Cais Teste", "-30.0, -26.5")
    refute has_element?(view, "#plan-proposal")
    render_click(view, "save", %{})
    render_click(view, "force", %{"id" => "102"})
    refute has_element?(view, "#plan-proposal")
    assert Trips.list_trips(scope) == []

    # Planned there, OSRM is down; moved back, the road already found is
    # planned again without asking, and the failure goes.
    FakeOsrm.start!(fn _ -> {503, "busy"} end)
    plan(view)
    render_async(view, 10_000)
    assert has_element?(view, "#plan-failed", "OSRM")
    place(view, "destination", "Cais Teste", "-30.0, -26.0")
    refute has_element?(view, "#plan-failed")
    plan(view)
    refute has_element?(view, "#plan-failed")
    assert has_element?(view, "#split-day-2", "Vila Teste C → Cais Teste")

    # A limit typed in, not planned yet: the plan goes too.
    view |> form("#plan-form", plan: %{min_lodgings: "4"}) |> render_change()
    refute has_element?(view, "#plan-proposal")
    plan(view, %{min_lodgings: "4"})
    assert has_element?(view, "#plan-save-button")
  end

  test "checks what the browser sends", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/trips/plan")

    # A zone is chosen from a list; one the list lacks is still refused.
    view
    |> form("#plan-form", plan: %{name: "", min_lodgings: "0"})
    |> render_submit(%{plan: %{time_zone: "Mar/Teste", limits: %{max_drive_minutes: "6:99"}}})

    assert has_element?(view, "#plan-form", "não é um fuso IANA conhecido")
    assert has_element?(view, "#plan-form", "é inválido")
    refute has_element?(view, "#plan-progress")

    # A point that is not "lat, lon" is not placed.
    view |> element("#plan-point-origin button[phx-click=edit_point]") |> render_click()

    view
    |> form("#plan-point-form", overnight_place: %{name: "Porto Teste", coordinates: "no mar"})
    |> render_submit()

    assert has_element?(view, "#plan-point-form")
    assert has_element?(view, "#plan-point-origin-name", "ainda não marcada")

    # Unknown points and towns change nothing.
    render_click(view, "edit_point", %{"point" => "via-7"})
    render_click(view, "remove_via", %{"point" => "via-x"})
    render_click(view, "force", %{"id" => "999"})
    render_click(view, "save", %{})
    assert has_element?(view, "#plan-form")
  end

  test "readers cannot open the planner", %{conn: conn, owner: owner} do
    {reader, _} = reader_fixture(owner)
    conn = log_in(recycle(conn), reader)
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/trips/plan")
  end
end
