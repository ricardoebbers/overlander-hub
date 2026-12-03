defmodule OverlanderWeb.TripLive.HistoryTest do
  @moduledoc "A trip's history and undoing a removal (#10). Made-up data only."
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Trips

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    %{scope: scope, trip: trip_fixture(scope)}
  end

  defp line_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#history > li[data-action]")
    |> LazyHTML.attribute("id")
  end

  defp newest(scope, trip), do: hd(Trips.list_changes(scope, trip))

  test "the editor links to it; each line says what, who, when, and the values before and after",
       %{conn: conn, scope: scope, owner: owner, trip: trip} do
    {:ok, day} = Trips.add_day(scope, trip, %{title: "Ida"})
    {:ok, day} = Trips.update_item(scope, day, %{drive_start: "08:00"})
    {:ok, _} = Trips.update_item(scope, day, %{drive_start: "07:30"})
    edit = newest(scope, trip)

    {:ok, editor, _} = live(conn, ~p"/trips/#{trip.id}")
    {:ok, view, _} = editor |> element("#trip-history") |> render_click() |> follow_redirect(conn)

    # Newest first: two edits, the day, the trip.
    assert length(line_ids(view)) == 4
    assert hd(line_ids(view)) == "changes-#{edit.id}"
    assert has_element?(view, "#changes-#{edit.id}", "Dia 1 · “Ida”")
    assert has_element?(view, "#changes-#{edit.id}", "Início da direção: 08:00 → 07:30")
    assert has_element?(view, "#changes-#{edit.id}", owner.name)
    refute has_element?(view, "#undo-#{edit.id}")
  end

  test "undoing a removed day puts it back with its legs, says so, and the line counts as undone",
       %{conn: conn, scope: scope, trip: trip} do
    {:ok, _} = Trips.add_day(scope, trip)
    {:ok, day} = Trips.add_day(scope, trip, %{title: "Volta"})
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho Teste"})
    {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :day, day.id))
    removal = newest(scope, trip)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}/history")
    assert has_element?(view, "#changes-#{removal.id}[data-action=removed]", "Dia 2 · “Volta”")

    view |> element("#undo-#{removal.id}") |> render_click()

    assert has_element?(view, "#flash-info", "Dia 2 · “Volta”")
    assert has_element?(view, "#changes-#{removal.id}[data-undone=true]")
    refute has_element?(view, "#undo-#{removal.id}")
    assert hd(line_ids(view)) == "changes-#{newest(scope, trip).id}"
    assert has_element?(view, "##{hd(line_ids(view))}[data-action=restored]")

    {:ok, editor, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(editor, "#day-#{day.id}", "Volta")
    assert has_element?(editor, "#leg-#{leg.id}")
  end

  test "an undo that cannot be done cleanly says why and changes nothing",
       %{conn: conn, scope: scope, trip: trip} do
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho Teste"})
    {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :leg, leg.id))
    leg_removed = newest(scope, trip)
    {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :day, day.id))

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}/history")
    view |> element("#undo-#{leg_removed.id}") |> render_click()

    assert has_element?(view, "#flash-error", "Desfaça essa remoção primeiro")
    assert has_element?(view, "#undo-#{leg_removed.id}")
    assert Trips.get_trip(scope, trip.id).days == []
  end

  test "older changes come a page at a time", %{conn: conn, scope: scope, trip: trip} do
    for n <- 1..Trips.history_page(),
        do: {:ok, _} = Trips.add_contact(scope, trip, %{name: "Contato #{n}", category: "other"})

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}/history")
    assert length(line_ids(view)) == Trips.history_page()

    view |> element("#history-more") |> render_click()
    assert length(line_ids(view)) == Trips.history_page() + 1
    assert has_element?(view, "#history > li[data-action=added]", "Viagem teste")
    refute has_element?(view, "#history-more")
  end

  test "exactly a page of changes offers no older ones", %{conn: conn, scope: scope, trip: trip} do
    # The trip's own line makes it a full page.
    for n <- 2..Trips.history_page(),
        do: {:ok, _} = Trips.add_contact(scope, trip, %{name: "Contato #{n}", category: "other"})

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}/history")
    assert length(line_ids(view)) == Trips.history_page()
    refute has_element?(view, "#history-more")
  end

  test "another trip's line cannot be undone from here", %{conn: conn, scope: scope, trip: trip} do
    other = trip_fixture(scope, %{name: "Outra"})
    {:ok, day} = Trips.add_day(scope, other)
    {:ok, _} = Trips.delete_item(scope, day)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}/history")
    render_click(view, "undo", %{"id" => newest(scope, other).id})
    assert Trips.get_trip(scope, other.id).days == []
  end
end
