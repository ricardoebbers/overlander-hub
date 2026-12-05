defmodule OverlanderWeb.TripLive.SplitPlannerTest do
  # The split into days on the trip page (#119). Made-up places on a grid in
  # open ocean; the fake drives a degree of longitude in two hours.
  use OverlanderWeb.ConnCase, async: true
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.FakeOsrm
  alias Overlander.Trips
  alias Overlander.Trips.{RouteLeg, Trip}

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-03-20]})

    FakeOsrm.start!(fn coordinates ->
      points =
        for pair <- String.split(coordinates, ";"),
            do: pair |> String.split(",") |> Enum.map(&String.to_float/1)

      [[lon1, _], [lon2, _]] = points
      degrees = abs(lon2 - lon1)

      {200,
       Jason.encode!(%{
         "code" => "Ok",
         "routes" => [
           %{
             "geometry" => %{"type" => "LineString", "coordinates" => points},
             "distance" => degrees * 100_000,
             "duration" => degrees * 7200
           }
         ]
       })}
    end)

    %{scope: scope, trip: trip}
  end

  defp add_place(view, name, coordinates, must_stop \\ false) do
    view |> element("#show-add-split-place") |> render_click()

    view
    |> form("#add-split-place",
      overnight_place: %{name: name, coordinates: coordinates, must_stop: to_string(must_stop)}
    )
    |> render_submit()
  end

  test "places, the road between them, limits and a proposal applied after review", %{
    conn: conn,
    scope: scope,
    trip: trip
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#split-empty")

    # A place is checked like a stop.
    view |> element("#show-add-split-place") |> render_click()
    assert has_element?(view, "#picker-add-split-place-map")

    view
    |> form("#add-split-place", overnight_place: %{name: "", coordinates: "no mar"})
    |> render_submit()

    # Refused: the form stays, with nothing stored.
    assert has_element?(view, "#add-split-place")
    assert Trips.get_trip(scope, trip.id).overnight_places == []
    view |> element("#add-split-place button", "Cancelar") |> render_click()

    for {name, lon} <- [{"Lugar A", -20}, {"Lugar B", -21}, {"Lugar C", -22}, {"Lugar D", -23}],
        do: add_place(view, name, "-30.0, #{lon}.0")

    [a, b, c, d] = Trips.get_trip(scope, trip.id).overnight_places
    assert has_element?(view, "#split-missing", "Lugar A → Lugar B")
    assert has_element?(view, "#split-stretch-#{b.id}", "ainda não conhecida")

    # The roads arrive in the background and the page follows on its own.
    assert :ok = perform_job(RouteLeg, %{trip_id: trip.id})
    assert has_element?(view, "#split-stretch-#{b.id}", "100 km · 2 h 00 min")
    assert has_element?(view, "#split-day-1", "Lugar A → Lugar D")

    # Four hours a day at most: two days. Typed in hours and minutes, shown back so.
    view
    |> form("#split-limits", split_limits: %{max_drive_minutes: "4:00", start: "sunrise"})
    |> render_submit()

    assert has_element?(view, "#split-limits-saved")
    assert Trip.split_limits(Trips.get_trip(scope, trip.id)).max_drive_minutes == 240

    assert has_element?(
             view,
             ~s(#split-limits input[name="split_limits[max_drive_minutes]"][value="4:00"])
           )

    assert has_element?(view, "#split-day-1", "Lugar A → Lugar C")
    assert has_element?(view, "#split-day-2", "Lugar C → Lugar D")
    assert has_element?(view, "#split-figures-1", "4 h 00 min ao volante")
    assert has_element?(view, "#split-figures-1", "(nascer do sol)")
    assert has_element?(view, "#split-action-1", "Novo dia")

    # A day already shaped by hand is kept unless the owner replaces it.
    {:ok, day} = Trips.add_day(scope, trip, %{title: "Dia teste"})
    {:ok, _} = Trips.add_leg(scope, day, %{name: "Feito à mão"})
    view |> element("#add-day") |> render_click()
    view |> element("#split-review") |> render_click()
    assert has_element?(view, "#split-review-panel", "1 dia")
    assert Trips.get_trip(scope, trip.id).days |> Enum.at(1) |> Map.fetch!(:legs) == []

    view |> element("#split-replace") |> render_change(%{"replace" => "true"})
    assert has_element?(view, "#split-review-panel", "2 dias")
    view |> element("#split-apply") |> render_click()
    assert render(view) =~ "2 dias planejados a partir da proposta."

    [one, two] = Trips.get_trip(scope, trip.id).days

    assert {one.title, Enum.map(one.legs, & &1.name)} ==
             {"Dia teste", ["Lugar A → Lugar B", "Lugar B → Lugar C"]}

    assert Enum.map(two.legs, & &1.name) == ["Lugar C → Lugar D"]
    assert has_element?(view, "#split-same")
    refute has_element?(view, "#split-review")

    # A must-stop place and a limit no split keeps.
    view |> element("#split-place-actions-#{c.id} button", "Editar") |> render_click()

    view
    |> form("#edit-split-place-#{c.id}", overnight_place: %{must_stop: "true"})
    |> render_submit()

    view
    |> form("#split-limits", split_limits: %{max_drive_minutes: "1h30"})
    |> render_submit()

    assert has_element?(
             view,
             ~s(#split-limits input[name="split_limits[max_drive_minutes]"][value="1:30"])
           )

    assert has_element?(view, "#split-no-fit", "Lugar A")
    assert has_element?(view, "#split-no-fit", "Lugar B")
    assert has_element?(view, "#split-no-fit", "mais que o seu máximo de 1 h 30 min")

    # Reordering and removing places.
    view
    |> element(~s(#split-place-actions-#{d.id} button[aria-label="Mover para cima"]))
    |> render_click()

    assert Enum.map(Trips.get_trip(scope, trip.id).overnight_places, & &1.id) ==
             [a.id, b.id, d.id, c.id]

    view |> element("#split-place-actions-#{a.id} button", "Remover") |> render_click()
    refute has_element?(view, "#split-place-#{a.id}")
  end

  test "a day whose hours followed the sun says so after the departure moves, and is refreshed (#184)",
       %{conn: conn, scope: scope, trip: trip} do
    for {name, lon} <- [{"Lugar A", -20.0}, {"Lugar B", -21.0}] do
      {:ok, _} =
        Trips.add_overnight_place(scope, trip, %{name: name, coordinates: "-30.0, #{lon}"})
    end

    assert :ok = perform_job(RouteLeg, %{trip_id: trip.id})
    {:ok, _} = Trips.update_split_limits(scope, trip, %{start: "dawn"})
    trip = Trips.get_trip(scope, trip.id)
    {:ok, days} = Trips.day_split(trip)
    assert {:ok, 1} = Trips.apply_day_split(scope, trip, days, false, false)
    [before] = Trips.get_trip(scope, trip.id).days

    {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: "2030-05-20"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#split-action-1", "Horário não segue mais o sol")

    # Kept unless the owner chooses to refresh it.
    view |> element("#split-review") |> render_click()
    assert has_element?(view, "#split-sun", "O dia 1 tem os trechos da proposta")
    assert has_element?(view, "#split-apply[disabled]")

    view |> element("#split-sun") |> render_change(%{"refresh_sun" => "true"})

    assert view
           |> element("#split-review-summary")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.text()
           |> String.split()
           |> Enum.join(" ") ==
             "Aplicar passa o horário de direção de 1 dia para o sol. " <>
               "Títulos, notas, fusos horários, hospedagens, candidatas e documentos exigidos ficam como estão."

    view |> element("#split-apply") |> render_click()

    [after_move] = Trips.get_trip(scope, trip.id).days
    assert after_move.drive_start != before.drive_start
    assert Enum.map(after_move.legs, & &1.id) == Enum.map(before.legs, & &1.id)
    assert has_element?(view, "#split-same")
  end

  test "a leg the split replaced comes back from the history, the split's legs staying (#188)",
       %{conn: conn, scope: scope, trip: trip} do
    for {name, lon} <- [{"Lugar A", -20.0}, {"Lugar B", -21.0}] do
      {:ok, _} =
        Trips.add_overnight_place(scope, trip, %{name: name, coordinates: "-30.0, #{lon}"})
    end

    assert :ok = perform_job(RouteLeg, %{trip_id: trip.id})
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Feito à mão"})
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Parada Teste"}))
    {:ok, days} = Trips.day_split(Trips.get_trip(scope, trip.id))
    assert {:ok, 1} = Trips.apply_day_split(scope, trip, days, true, false)
    [_applied, replaced | _] = Trips.list_changes(scope, trip)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}/history")
    line = "#changes-#{replaced.id}[data-action=replaced]"
    assert has_element?(view, line, "Substituição pela divisão em dias")
    assert has_element?(view, line, "Dia 1 · Trecho “Feito à mão”")

    assert has_element?(
             view,
             line,
             "Desfazer devolve o trecho ao seu lugar no dia; os trechos da divisão ficam."
           )

    view |> element("#undo-#{replaced.id}") |> render_click()

    assert has_element?(view, "#flash-info", "Restaurado: Dia 1 · Trecho “Feito à mão”.")
    assert has_element?(view, "#changes-#{replaced.id}[data-undone=true]")
    refute has_element?(view, "#undo-#{replaced.id}")

    [back] = Trips.get_trip(scope, trip.id).days
    assert Enum.map(back.legs, & &1.name) == ["Feito à mão", "Lugar A → Lugar B"]
    assert [%{name: "Parada Teste"}] = hd(back.legs).stops
  end

  test "a split that changed since the review is not applied", %{
    conn: conn,
    scope: scope,
    trip: trip
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    add_place(view, "Lugar A", "-30.0, -20.0")
    add_place(view, "Lugar B", "-30.0, -21.0")

    # A road arriving while a place is being typed keeps what was typed.
    view |> element("#show-add-split-place") |> render_click()

    view
    |> element("#add-split-place")
    |> render_change(%{overnight_place: %{name: "Lugar C", coordinates: ""}})

    assert :ok = perform_job(RouteLeg, %{trip_id: trip.id})
    assert has_element?(view, "#split-day-1", "Lugar A → Lugar B")
    assert has_element?(view, ~s(#add-split-place input[value="Lugar C"]))
    view |> element("#add-split-place button", "Cancelar") |> render_click()

    view |> element("#split-review") |> render_click()
    {:ok, _} = Trips.update_split_limits(scope, trip, %{start: "dawn"})
    view |> element("#split-apply") |> render_click()

    assert has_element?(view, "#split-changed")
    assert Trips.get_trip(scope, trip.id).days == []
  end

  test "limits take hours and minutes, or plain minutes; anything else is refused (#232)", %{
    conn: conn,
    scope: scope,
    trip: trip
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    field = &~s(#split-limits input[name="split_limits[#{&1}]"])

    # The defaults read as hours and minutes, with a hint above the field.
    assert has_element?(view, field.("max_drive_minutes") <> ~s([value="8:00"]))
    assert has_element?(view, "#split-limits", "Horas e minutos")

    view
    |> form("#split-limits",
      split_limits: %{max_drive_minutes: "6h 45", break_minutes: "45", daylight_minutes: "1:05"}
    )
    |> render_submit()

    assert %{max_drive_minutes: 405, break_minutes: 45, daylight_minutes: 65} =
             Trip.split_limits(Trips.get_trip(scope, trip.id))

    assert has_element?(view, field.("max_drive_minutes") <> ~s([value="6:45"]))
    assert has_element?(view, field.("break_minutes") <> ~s([value="0:45"]))
    assert has_element?(view, field.("daylight_minutes") <> ~s([value="1:05"]))

    for typed <- ["8:75", "oito", "8:30:00", "0:"] do
      view
      |> form("#split-limits", split_limits: %{max_drive_minutes: typed})
      |> render_submit()

      assert has_element?(view, "#split-limits", "é inválido")
      # What was typed stays, to be corrected.
      assert has_element?(view, field.("max_drive_minutes") <> ~s([value="#{typed}"]))
    end

    assert Trip.split_limits(Trips.get_trip(scope, trip.id)).max_drive_minutes == 405
  end
end
