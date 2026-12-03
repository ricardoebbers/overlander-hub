defmodule OverlanderWeb.TodayLiveTest do
  @moduledoc "The owner's \"Today\" page (#29). Made-up data only."
  # Not async: readings other tests ingest reach the page through the global
  # PubSub topic.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.EnvelopeFixtures
  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Telemetry
  alias Overlander.Trips

  setup :log_in_owner

  # Day 2 is today: the departure was yesterday in the trip's zone (UTC).
  defp trip_in_progress(owner) do
    scope = Scope.for_user(owner)
    yesterday = Date.add(Date.utc_today(), -1)
    trip = trip_fixture(scope, %{name: "Viagem teste", departure_date: yesterday})
    {:ok, one} = Trips.add_day(scope, trip, %{title: "Saída"})

    {:ok, _} =
      Trips.add_lodging(scope, one, lodging_attrs(%{nights: 2, phone: "+55 11 0000-0000"}))

    {:ok, two} = Trips.add_day(scope, trip, %{title: "Fronteira", is_border_day: true})
    {:ok, _} = Trips.add_requirement(scope, two, %{document_kind: "Passaporte"})
    {:ok, leg} = Trips.add_leg(scope, two, %{name: "Trecho teste"})
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Ponto A", kind: "start"}))
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Ponto B", kind: "border"}))
    {:ok, _} = Trips.add_checklist_item(scope, trip, %{label: "Seguro", category: "Docs"})
    {:ok, _} = Trips.start_trip(scope, trip)
    trip
  end

  defp item(view, label) do
    view
    |> element("#today-checklist li", label)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("data-done")
    |> hd()
  end

  test "with no trip it says so", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/today")
    assert has_element?(view, "#today-none")
    refute has_element?(view, "#today-checklist")
  end

  test "before departure it says so and what needs attention", %{conn: conn, owner: owner} do
    trip_fixture(Scope.for_user(owner), %{name: "Planejada", departure_date: ~D[2031-05-10]})
    {:ok, view, _html} = live(conn, ~p"/today")

    assert has_element?(view, "#today-before-departure", "10/05/2031")
    assert has_element?(view, "#today-warnings", "Nada precisa de atenção")
    refute has_element?(view, "#today-day")
  end

  test "today's day: warnings, leg and stops, the stay, the checklist and the days done", %{
    conn: conn,
    owner: owner
  } do
    trip = trip_in_progress(owner)
    {:ok, view, _html} = live(conn, ~p"/today")

    assert has_element?(view, "header", "Dia 2")
    assert has_element?(view, "#today-warnings [id^=today-gaps-]", "Passaporte")
    assert has_element?(view, "#today-before-open", "1 item ainda aberto")
    assert has_element?(view, "#today-day", "Ponto B")
    assert has_element?(view, "#today-day", "Dia de fronteira")
    # The stay of day 1 lasts two nights: day 2 sleeps there too.
    assert has_element?(view, "#today-lodging", "Pousada Teste")
    assert has_element?(view, "#today-checklist", "Documentos exigidos pela fronteira à mão")
    assert has_element?(view, "#today-checklist-progress", "0 de 11 feitos")

    view
    |> element(~s(#today-checklist input[phx-value-label="Water and snacks in the car"]))
    |> render_click()

    assert item(view, "Água e lanches no carro") == "true"
    assert has_element?(view, "#today-checklist-progress", "1 de 11 feitos")

    # A label not on the list is refused.
    render_click(view, "tick", %{"label" => "Anything", "done" => "true"})
    assert has_element?(view, "#today-checklist-progress", "1 de 11 feitos")

    # Day 1, from the days done: its own list, no warnings, a way back.
    view |> element("#today-history a", "Dia 1") |> render_click()
    assert_patch(view, ~p"/today?day=1")
    assert has_element?(view, "#today-past")
    refute has_element?(view, "#today-warnings")
    assert has_element?(view, "#today-checklist-progress", "0 de 7 feitos")
    assert has_element?(view, "#today-checklist", "Só se marca sozinho no próprio dia")

    # A day that is not done yet is not shown from the link.
    {:ok, view, _html} = live(conn, ~p"/today?day=3")
    refute has_element?(view, "#today-past")
    assert trip.id == Trips.current_trip(Scope.for_user(owner)).id
  end

  test "the fuel item ticks itself from a fresh reading as it arrives", %{
    conn: conn,
    owner: owner
  } do
    trip_in_progress(owner)
    {:ok, view, _html} = live(conn, ~p"/today")
    assert has_element?(view, "#today-checklist", "Sem leitura recente")
    assert item(view, "Tanque pelo menos pela metade") == "false"

    {:ok, :inserted, _} =
      Telemetry.ingest(
        envelope(%{"ts" => ts_ago(1), "type" => "obd.snapshot", "data" => %{"fuel_pct" => 62}})
      )

    assert render(view) =~ "Medido: 62 %"
    assert item(view, "Tanque pelo menos pela metade") == "true"

    # An older reading arriving late (a hub emptying its outbox) changes nothing.
    {:ok, :inserted, _} =
      Telemetry.ingest(
        envelope(%{"ts" => ts_ago(600), "type" => "obd.snapshot", "data" => %{"fuel_pct" => 10}})
      )

    assert render(view) =~ "Medido: 62 %"
    assert item(view, "Tanque pelo menos pela metade") == "true"
  end

  test "after the last day it says so and lists every day", %{conn: conn, owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: Date.add(Date.utc_today(), -5)})
    {:ok, _} = Trips.add_day(scope, trip)
    {:ok, _} = Trips.start_trip(scope, trip)

    {:ok, view, _html} = live(conn, ~p"/today")
    assert has_element?(view, "#today-off-plan")
    assert has_element?(view, "#today-history a", "Dia 1")
  end

  test "a trip started before its departure date was set says so", %{conn: conn, owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope)
    {:ok, _} = Trips.add_day(scope, trip)
    {:ok, _} = Trips.start_trip(scope, trip)

    {:ok, view, _html} = live(conn, ~p"/today")
    assert has_element?(view, "#today-off-plan", "Data de saída a definir")
    refute has_element?(view, "#today-checklist")
  end
end
