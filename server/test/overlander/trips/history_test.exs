defmodule Overlander.Trips.HistoryTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Trips
  alias Overlander.Trips.{Change, ChecklistItem, Day, Leg, Lodging, Stop, Trip}

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    %{scope: scope, owner: owner, trip: trip_fixture(scope)}
  end

  defp lines(scope, trip), do: Trips.list_changes(scope, trip)

  defp latest(scope, trip), do: hd(lines(scope, trip))

  defp day_list(scope, trip), do: Trips.get_trip(scope, trip.id).days

  describe "the history" do
    test "says who added, edited, moved and removed what, newest first",
         %{scope: scope, owner: owner, trip: trip} do
      {:ok, one} = Trips.add_day(scope, trip, %{title: "Ida"})
      {:ok, _two} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, one, %{name: "Trecho Teste"})
      {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Posto Teste"}))

      {:ok, _} =
        Trips.update_item(scope, Trips.get_item(trip, :day, one.id), %{
          drive_start: "08:00",
          drive_end: "17:00"
        })

      {:ok, _} =
        Trips.update_item(scope, Trips.get_item(trip, :day, one.id), %{drive_start: "07:30"})

      :ok = Trips.move_item(scope, Trips.get_item(trip, :day, one.id), 2)
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :stop, stop.id))

      assert [
               removed,
               moved,
               edited,
               _first_edit,
               stop_added,
               leg_added,
               _two_added,
               day_added,
               trip_added
             ] =
               lines(scope, trip)

      assert {trip_added.item_type, trip_added.action, trip_added.label} ==
               {"trip", "added", "Viagem teste"}

      assert {day_added.item_type, day_added.action, day_added.day, day_added.label} ==
               {"day", "added", 1, "Ida"}

      assert {leg_added.item_type, leg_added.day, leg_added.label} == {"leg", 1, "Trecho Teste"}

      assert {stop_added.item_type, stop_added.day, stop_added.label} ==
               {"stop", 1, "Posto Teste"}

      # Only the field that changed, with its value before and after.
      assert {edited.action, edited.diff} ==
               {"edited", %{"drive_start" => ["08:00:00", "07:30:00"]}}

      assert {moved.action, moved.day, moved.diff} ==
               {"moved", 1, %{"position" => [1, 2]}}

      # The stop is on day 2 now that the day moved.
      assert {removed.item_type, removed.action, removed.day, removed.label} ==
               {"stop", "removed", 2, "Posto Teste"}

      assert removed.snapshot["name"] == "Posto Teste"
      assert Enum.all?(lines(scope, trip), &(&1.user.id == owner.id))
    end

    test "a form saved unchanged, or refused, writes no line", %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip, %{title: "Ida"})
      count = length(lines(scope, trip))

      {:ok, _} = Trips.update_item(scope, day, %{title: "Ida"})
      assert {:error, _} = Trips.update_item(scope, day, %{time_zone: "Mars/Olympus"})
      assert {:error, _} = Trips.add_contact(scope, trip, %{name: ""})

      assert length(lines(scope, trip)) == count
    end

    test "only the owner reads it or undoes", %{scope: scope, owner: owner, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.delete_item(scope, day)
      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)

      assert Trips.list_changes(rscope, trip) == []
      assert {:error, :forbidden} = Trips.undo_change(rscope, latest(scope, trip))
    end

    test "pages go back from the oldest line shown", %{scope: scope, trip: trip} do
      for n <- 1..(Trips.history_page() + 2),
          do:
            {:ok, _} = Trips.add_contact(scope, trip, %{name: "Contato #{n}", category: "other"})

      page = lines(scope, trip)
      assert length(page) == Trips.history_page()
      older = Trips.list_changes(scope, trip, List.last(page).id)
      # Two more contacts and the trip itself.
      assert Enum.map(older, & &1.label) == ["Contato 2", "Contato 1", "Viagem teste"]
    end

    test "starting and finishing, by hand or by the ticker, and importing", %{scope: scope} do
      trip =
        trip_fixture(scope, %{name: "Partida", departure_date: ~D[2026-06-01]})

      Repo.update_all(from(t in Trip, where: t.id == ^trip.id),
        set: [inserted_at: ~U[2026-05-01 00:00:00Z]]
      )

      [_started] = Trips.start_due_trips(~U[2026-06-01 08:00:00Z])
      {:ok, _} = Trips.finish_trip(scope, Repo.get!(Trip, trip.id))

      assert [finished, started | _] = lines(scope, trip)
      assert {started.action, started.user} == {"started", nil}
      assert {finished.action, finished.user_id} == {"finished", scope.user.id}

      {:ok, imported} =
        Trips.import_trip(scope, Trips.export_trip(Trips.get_trip(scope, trip.id)))

      assert [%Change{action: "imported", label: "Partida"}] = lines(scope, imported)
    end

    test "the split's limits record what changed", %{scope: scope, trip: trip} do
      {:ok, _} = Trips.update_split_limits(scope, trip, %{max_drive_minutes: 300})

      assert %Change{item_type: "split_limits", action: "edited", label: nil, diff: diff} =
               latest(scope, trip)

      assert diff == %{"max_drive_minutes" => [480, 300]}
    end

    test "picking a candidate records the stay it replaced", %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_lodging(scope, day, lodging_attrs(%{name: "Antiga"}))

      {:ok, candidate} =
        Trips.add_stay_candidate(scope, day, %{name: "Nova", coordinates: "-30.5, -20.25"})

      {:ok, _} = Trips.pick_stay_candidate(scope, candidate)

      assert %Change{item_type: "lodging", action: "picked", label: "Nova", diff: diff} =
               latest(scope, trip)

      assert diff["name"] == ["Antiga", "Nova"]

      # Picked again with nothing new: no line.
      count = length(lines(scope, trip))
      {:ok, _} = Trips.pick_stay_candidate(scope, candidate)
      assert length(lines(scope, trip)) == count
    end

    test "the before-departure list: ticks are not history; a removal is undone from either side",
         %{scope: scope, trip: trip} do
      {:ok, item} =
        Trips.add_checklist_item(scope, trip, %{label: "Revisar carro", category: "car"})

      count = length(lines(scope, trip))
      {:ok, item} = Trips.tick_checklist_item(scope, item, true)
      assert length(lines(scope, trip)) == count

      {:ok, item} = Trips.remove_checklist_item(scope, item)
      removal = latest(scope, trip)
      assert {removal.item_type, removal.action} == {"checklist_item", "removed"}

      assert {:ok, _} = Trips.undo_change(scope, removal)
      assert Repo.get!(ChecklistItem, item.id).removed_at == nil

      assert {"checklist_item", "restored"} ==
               {latest(scope, trip).item_type, latest(scope, trip).action}

      # Restored from the list instead: the removal line counts as undone too.
      {:ok, item} = Trips.remove_checklist_item(scope, Repo.get!(ChecklistItem, item.id))
      removal = latest(scope, trip)
      {:ok, _} = Trips.restore_checklist_item(scope, item)
      assert {:error, :already_undone} = Trips.undo_change(scope, removal)

      # Restored again from a stale tab: nothing to put back, no line.
      count = length(lines(scope, trip))
      {:ok, _} = Trips.restore_checklist_item(scope, item)
      assert length(lines(scope, trip)) == count
    end

    test "goes with the trip", %{scope: scope, trip: trip} do
      {:ok, _} = Trips.add_day(scope, trip)
      Repo.delete!(trip)
      assert Repo.aggregate(from(c in Change, where: c.trip_id == ^trip.id), :count) == 0
    end
  end

  describe "undoing a removal" do
    test "puts a day back in its place with all it held, the same ids, and renumbers",
         %{scope: scope, trip: trip} do
      {:ok, first} = Trips.add_day(scope, trip)
      {:ok, day} = Trips.add_day(scope, trip, %{title: "Fronteira", is_border_day: true})
      {:ok, last} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "A"}))
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "B", kind: "end"}))

      {:ok, candidate} =
        Trips.add_stay_candidate(scope, day, %{
          name: "Pousada",
          coordinates: "-30.5, -20.25",
          price_per_night: "120.50",
          supermarkets: [%{name: "Mercado", coordinates: "-30.5, -20.26", walk_m: 300}]
        })

      {:ok, _} = Trips.pick_stay_candidate(scope, candidate)
      {:ok, _} = Trips.add_requirement(scope, day, %{document_kind: "Passaporte"})
      {:ok, _} = Trips.add_road(scope, day, %{name: "BR-000", state: "fine"})

      {:ok, _} =
        Trips.tick_daily_item(
          scope,
          Trips.get_trip(scope, trip.id),
          day,
          "Water and snacks in the car",
          true
        )

      {:ok, deadline} =
        Trips.add_checklist_item(scope, trip, %{
          label: "Seguro",
          category: "documents",
          deadline: "day",
          days_before: 2,
          day_id: day.id
        })

      {:ok, moved_on} =
        Trips.add_checklist_item(scope, trip, %{
          label: "Vacina",
          category: "pet",
          deadline: "day",
          days_before: 5,
          day_id: day.id
        })

      before = Trips.get_trip(scope, trip.id)
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :day, day.id))
      removal = latest(scope, trip)

      # Meanwhile one item stops counting from a day: it is left as it is.
      {:ok, _} =
        Trips.update_checklist_item(scope, Repo.get!(ChecklistItem, moved_on.id), %{
          deadline: "departure",
          days_before: 5
        })

      assert Enum.map(day_list(scope, trip), &{&1.id, &1.position}) == [
               {first.id, 1},
               {last.id, 2}
             ]

      assert Repo.get!(ChecklistItem, deadline.id).day_id == nil

      assert {removal.item_type, removal.day, removal.label} == {"day", 2, "Fronteira"}
      assert {:ok, %Change{undone_at: %DateTime{}}} = Trips.undo_change(scope, removal)

      after_undo = Trips.get_trip(scope, trip.id)
      assert after_undo.days == before.days
      assert Repo.get!(ChecklistItem, deadline.id).day_id == day.id

      assert %ChecklistItem{deadline: "departure", day_id: nil} =
               Repo.get!(ChecklistItem, moved_on.id)

      assert Repo.exists?(
               from i in ChecklistItem,
                 where:
                   i.day_id == ^day.id and i.label == "Water and snacks in the car" and i.done
             )

      assert %Change{item_type: "day", action: "restored", day: 2} = latest(scope, trip)
      assert {:error, :already_undone} = Trips.undo_change(scope, removal)
    end

    test "a leg comes back with its stops, among the day's legs", %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, one} = Trips.add_leg(scope, day, %{name: "Um"})
      {:ok, two} = Trips.add_leg(scope, day, %{name: "Dois"})
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Três"})
      {:ok, _} = Trips.add_stop(scope, two, stop_attrs(%{name: "Parada"}))

      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :leg, two.id))
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :leg, one.id))
      [one_removed, two_removed | _] = lines(scope, trip)

      {:ok, _} = Trips.undo_change(scope, two_removed)
      assert [{"Três", 1}, {"Dois", 2}] == legs(scope, trip)
      {:ok, _} = Trips.undo_change(scope, one_removed)
      assert [{"Um", 1}, {"Três", 2}, {"Dois", 3}] == legs(scope, trip)
      assert [%Stop{name: "Parada"}] = Repo.preload(Repo.get!(Leg, two.id), :stops).stops
    end

    test "is refused, with nothing put back, when the item's day is gone",
         %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :leg, leg.id))
      leg_removed = latest(scope, trip)
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :day, day.id))

      assert {:error, :parent_gone} = Trips.undo_change(scope, leg_removed)
      refute Repo.get(Leg, leg.id)
      assert Repo.reload!(leg_removed).undone_at == nil
    end

    test "a stay is refused on a day that has another, or when it would share a night",
         %{scope: scope, trip: trip} do
      {:ok, one} = Trips.add_day(scope, trip)
      {:ok, two} = Trips.add_day(scope, trip)
      {:ok, stay} = Trips.add_lodging(scope, two, lodging_attrs(%{name: "Primeira"}))
      {:ok, _} = Trips.delete_item(scope, stay)
      removal = latest(scope, trip)

      {:ok, other} = Trips.add_lodging(scope, two, lodging_attrs(%{name: "Outra"}))
      assert {:error, :day_has_stay} = Trips.undo_change(scope, removal)

      {:ok, _} = Trips.delete_item(scope, other)
      {:ok, _} = Trips.add_lodging(scope, one, lodging_attrs(%{name: "Longa", nights: 2}))
      assert {:error, {:overlaps, 1}} = Trips.undo_change(scope, removal)
      refute Repo.get(Lodging, stay.id)
    end

    test "a requirement needs a border day; a document must not expire before one",
         %{scope: scope, trip: trip} do
      {:ok, trip} = Trips.update_trip(scope, trip, %{departure_date: ~D[2030-01-10]})
      {:ok, day} = Trips.add_day(scope, trip, %{is_border_day: true})
      {:ok, requirement} = Trips.add_requirement(scope, day, %{document_kind: "Visto"})

      {:ok, document} =
        Trips.add_document(scope, trip, document_attrs(%{valid_until: ~D[2030-02-01]}))

      {:ok, _} = Trips.delete_item(scope, document)
      document_removed = latest(scope, trip)
      {:ok, _} = Trips.delete_item(scope, requirement)
      requirement_removed = latest(scope, trip)

      {:ok, _} = Trips.update_item(scope, Repo.get!(Day, day.id), %{is_border_day: false})
      assert {:error, :not_border_day} = Trips.undo_change(scope, requirement_removed)

      {:ok, day} = Trips.update_item(scope, Repo.get!(Day, day.id), %{is_border_day: true})
      {:ok, _} = Trips.add_requirement(scope, day, %{document_kind: "Passaporte"})

      {:ok, _} =
        Trips.update_trip(scope, Repo.get!(Trip, trip.id), %{departure_date: ~D[2030-03-01]})

      assert {:error, {:expires, 1}} = Trips.undo_change(scope, document_removed)

      {:ok, _} =
        Trips.update_trip(scope, Repo.get!(Trip, trip.id), %{departure_date: ~D[2030-01-10]})

      assert {:ok, _} = Trips.undo_change(scope, document_removed)
      assert {:ok, _} = Trips.undo_change(scope, requirement_removed)
    end

    test "a traveller already back is refused; an edit cannot be undone", %{
      scope: scope,
      trip: trip
    } do
      {:ok, traveller} = Trips.add_traveller(scope, trip, %{type: "pet", name: "Bicho"})
      {:ok, _} = Trips.delete_item(scope, traveller)
      removal = latest(scope, trip)
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "pet", name: "Bicho"})
      assert {:error, :already_there} = Trips.undo_change(scope, removal)

      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.update_item(scope, day, %{title: "Novo"})
      assert {:error, :not_undoable} = Trips.undo_change(scope, latest(scope, trip))
    end

    test "an overnight place, a road, a contact and a candidate come back",
         %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, place} = Trips.add_overnight_place(scope, trip, stop_attrs(%{name: "Lugar"}))
      {:ok, road} = Trips.add_road(scope, day, %{name: "BR-000", state: "risk"})
      {:ok, contact} = Trips.add_contact(scope, trip, %{name: "Guincho", category: "garage"})

      {:ok, candidate} =
        Trips.add_stay_candidate(scope, day, %{name: "Pousada", coordinates: "-30.5, -20.25"})

      for item <- [place, road, contact, candidate] do
        {:ok, _} = Trips.delete_item(scope, item)
        assert {:ok, _} = Trips.undo_change(scope, latest(scope, trip))
        assert Repo.reload!(item).id == item.id
      end
    end
  end

  defp legs(scope, trip) do
    [day] = day_list(scope, trip)
    Enum.map(day.legs, &{&1.name, &1.position})
  end
end
