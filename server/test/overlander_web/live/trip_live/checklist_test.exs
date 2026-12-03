defmodule OverlanderWeb.TripLive.ChecklistTest do
  @moduledoc "The trip page's \"before departure\" list (#116). Made-up items only."
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Trips
  alias OverlanderWeb.TripLive.Labels

  setup :log_in_owner

  # Dates follow today, as the page does (the trip's zone is UTC).
  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    today = Date.utc_today()
    trip = trip_fixture(scope, %{departure_date: Date.add(today, 20)})
    for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, today: today, trip: Trips.get_trip(scope, trip.id)}
  end

  defp item_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#checklist > li")
    |> LazyHTML.attribute("id")
  end

  defp item_id(scope, trip, label) do
    Enum.find(Trips.get_trip(scope, trip.id).checklist_items, &(&1.label == label)).id
  end

  defp add(view, params) do
    view |> element("#checklist-add") |> render_click()
    # The deadline's fields appear once its kind is chosen.
    view
    |> form("#checklist-form", checklist_item: Map.take(params, [:deadline]))
    |> render_change()

    view |> form("#checklist-form", checklist_item: params) |> render_submit()
  end

  defp date(today, days), do: today |> Date.add(days) |> Labels.date()

  test "adds items with a deadline; overdue and due within a week come first; n of m done",
       %{conn: conn, scope: scope, trip: trip, today: today} do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#before-departure", "Nada a fazer ainda")
    refute has_element?(view, "#checklist-progress")

    add(view, %{
      label: "Renovar documento de Pessoa Teste",
      category: "Documentos",
      deadline: "departure",
      days_before: "10"
    })

    add(view, %{label: "Comprar adaptador", category: "Compras", deadline: ""})

    add(view, %{
      label: "Contratar seguro",
      category: "Seguro",
      deadline: "date",
      date: Date.to_iso8601(Date.add(today, -1))
    })

    add(view, %{
      label: "Atestado do Pet Teste",
      category: "Pet",
      deadline: "departure",
      days_before: "15",
      from_days_before: "30"
    })

    [docs, adapter, insurance, pet] =
      for label <- [
            "Renovar documento de Pessoa Teste",
            "Comprar adaptador",
            "Contratar seguro",
            "Atestado do Pet Teste"
          ],
          do: item_id(scope, trip, label)

    assert has_element?(view, "#checklist-progress", "0 de 4 feitos")

    assert item_ids(view) ==
             Enum.map([insurance, pet, docs, adapter], &"checklist-item-#{&1}")

    assert has_element?(view, "#checklist-item-#{insurance}[data-status=overdue]", "Atrasado")
    assert has_element?(view, "#checklist-due-#{insurance}", "Até #{date(today, -1)}")
    assert has_element?(view, "#checklist-item-#{pet}[data-status=soon]", "Vence em 5 dias")

    assert has_element?(
             view,
             "#checklist-due-#{pet}",
             "De 30 a 15 dias antes da saída · #{date(today, -10)} – #{date(today, 5)}"
           )

    assert has_element?(view, "#checklist-item-#{docs}[data-status=later]")

    assert has_element?(
             view,
             "#checklist-due-#{docs}",
             "10 dias antes da saída · até #{date(today, 10)}"
           )

    refute has_element?(view, "#checklist-due-#{adapter}")
    # Suggested again for the next item.
    assert has_element?(view, "#checklist-categories option[value=Documentos]")
  end

  test "a missing text or a window that opens after its deadline is refused in the form",
       %{conn: conn, scope: scope, trip: trip} do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    html =
      add(view, %{
        label: "",
        category: "x",
        deadline: "departure",
        days_before: "3",
        from_days_before: "1"
      })

    assert html =~ "não pode ser depois do prazo"
    assert has_element?(view, "#checklist-form")
    assert Trips.get_trip(scope, trip.id).checklist_items == []
  end

  test "moving the departure moves the deadlines, and a removed day is shown as such",
       %{conn: conn, scope: scope, trip: trip, today: today} do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    [_day1, _day2, day3] = trip.days

    add(view, %{
      label: "Separar papéis da fronteira",
      category: "Documentos",
      deadline: "day",
      day_id: to_string(day3.id),
      days_before: "1"
    })

    id = item_id(scope, trip, "Separar papéis da fronteira")
    # Day 3 is departure + 2.
    assert has_element?(
             view,
             "#checklist-due-#{id}",
             "1 dia antes do Dia 3 · até #{date(today, 21)}"
           )

    view |> element("#edit-trip") |> render_click()

    view
    |> form("#trip-form", trip: %{departure_date: Date.to_iso8601(Date.add(today, 30))})
    |> render_submit()

    assert has_element?(
             view,
             "#checklist-due-#{id}",
             "1 dia antes do Dia 3 · até #{date(today, 31)}"
           )

    view
    |> element("#actions-day-#{day3.id} button[phx-click=delete]")
    |> render_click()

    assert has_element?(view, "#checklist-item-#{id}", "Separar papéis da fronteira")
    assert has_element?(view, "#checklist-item-#{id}[data-status=undated]")

    assert has_element?(
             view,
             "#checklist-due-#{id}",
             "O dia dele foi removido: edite para escolher outro"
           )

    assert has_element?(view, "#checklist-due-#{id}", "1 dia antes de um dia que foi removido")

    # Picking another day gives it dates again.
    view |> element("#checklist-item-#{id} button[phx-click=checklist_edit]") |> render_click()
    [day1 | _] = Trips.get_trip(scope, trip.id).days

    view
    |> form("#checklist-form", checklist_item: %{day_id: to_string(day1.id)})
    |> render_submit()

    assert has_element?(
             view,
             "#checklist-due-#{id}",
             "1 dia antes do Dia 1 · até #{date(today, 29)}"
           )
  end

  test "ticks, hides done items, removes one and restores it",
       %{conn: conn, scope: scope, trip: trip} do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    add(view, %{label: "Revisar o carro", category: "Carro", deadline: ""})
    add(view, %{label: "Comprar adaptador", category: "Compras", deadline: ""})
    car = item_id(scope, trip, "Revisar o carro")
    adapter = item_id(scope, trip, "Comprar adaptador")
    refute has_element?(view, "#checklist-hide-done")

    view |> element("#checklist-done-#{car}") |> render_click()
    assert has_element?(view, "#checklist-progress", "1 de 2 feitos")
    assert has_element?(view, "#checklist-done-#{car}[checked]")
    # Done items go last.
    assert item_ids(view) == ["checklist-item-#{adapter}", "checklist-item-#{car}"]

    view |> element("#checklist-hide-done") |> render_click()
    assert has_element?(view, "#checklist-hide-done[aria-pressed=true]")
    refute has_element?(view, "#checklist-item-#{car}")
    assert has_element?(view, "#checklist-progress", "1 de 2 feitos")

    view |> element("#checklist-hide-done") |> render_click()
    view |> element("#checklist-done-#{car}") |> render_click()
    assert has_element?(view, "#checklist-progress", "0 de 2 feitos")

    view
    |> element("#checklist-item-#{adapter} button[phx-click=checklist_remove]")
    |> render_click()

    refute has_element?(view, "#checklist-item-#{adapter}")
    assert has_element?(view, "#checklist-progress", "0 de 1 feitos")
    assert has_element?(view, "#checklist-removed", "Removidos (1)")

    view |> element("#checklist-removed-#{adapter} button") |> render_click()
    assert has_element?(view, "#checklist-item-#{adapter}", "Comprar adaptador")
    refute has_element?(view, "#checklist-removed")
    assert has_element?(view, "#checklist-progress", "0 de 2 feitos")
  end

  test "an item being edited stays in view: hidden done, removed, a new day",
       %{conn: conn, scope: scope, trip: trip} do
    {:ok, done} = Trips.add_checklist_item(scope, trip, %{label: "Feito", category: "A"})
    {:ok, _} = Trips.tick_checklist_item(scope, done, true)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#checklist-hide-done") |> render_click()
    refute has_element?(view, "#checklist-item-#{done.id}")

    render_click(view, "checklist_edit", %{"id" => to_string(done.id)})
    assert has_element?(view, "#checklist-item-#{done.id} #checklist-form")

    # Past midnight the statuses are worked out again; the open form stays.
    send(view.pid, :checklist_day)
    assert has_element?(view, "#checklist-item-#{done.id} #checklist-form")

    view
    |> element("#checklist-item-#{done.id} button[phx-click=checklist_remove]")
    |> render_click()

    view |> element("#checklist-removed-#{done.id} button") |> render_click()
    # Back on the list (hidden, being done), without its old form.
    assert has_element?(view, "#checklist-progress", "1 de 1 feitos")
    refute has_element?(view, "#checklist-form")
  end

  test "edits an item's text and category", %{conn: conn, scope: scope, trip: trip} do
    {:ok, _} = Trips.add_checklist_item(scope, trip, %{label: "Velho", category: "A"})
    id = item_id(scope, trip, "Velho")
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#checklist-item-#{id} button[phx-click=checklist_edit]") |> render_click()

    view
    |> form("#checklist-form", checklist_item: %{label: "Novo", category: "B"})
    |> render_submit()

    assert has_element?(view, "#checklist-item-#{id}", "Novo")
    refute has_element?(view, "#checklist-form")
  end

  test "an id from elsewhere changes nothing", %{conn: conn, scope: scope, trip: trip} do
    other = trip_fixture(scope)
    {:ok, item} = Trips.add_checklist_item(scope, other, %{label: "Outra", category: "A"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    for event <- ~w(checklist_tick checklist_remove checklist_restore checklist_edit) do
      render_click(view, event, %{"id" => to_string(item.id), "done" => "true"})
    end

    render_click(view, "checklist_tick", %{"id" => ["x"]})
    refute has_element?(view, "#checklist-form")
    assert [%{done: false, removed_at: nil}] = Trips.get_trip(scope, other.id).checklist_items
  end
end
