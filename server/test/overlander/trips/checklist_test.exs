defmodule Overlander.Trips.ChecklistTest do
  @moduledoc "The trip's \"before departure\" list (#116, ADR 0015). Made-up items only."
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Trips
  alias Overlander.Trips.{ChecklistItem, Trip}

  # Noon UTC on 2030-03-01: "today" in the trip's zone (Etc/UTC).
  @now ~U[2030-03-01 12:00:00Z]

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-03-21]})
    for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, owner: owner, trip: Trips.get_trip(scope, trip.id)}
  end

  defp add(scope, trip, attrs) do
    {:ok, item} =
      Trips.add_checklist_item(scope, trip, Map.merge(%{label: "Item", category: "Geral"}, attrs))

    item
  end

  defp reload(scope, trip), do: Trips.get_trip(scope, trip.id)

  defp due(scope, trip, item) do
    trip = reload(scope, trip)
    trip.checklist_items |> Enum.find(&(&1.id == item.id)) |> ChecklistItem.due(trip)
  end

  defp day(trip, position), do: Enum.find(trip.days, &(&1.position == position))

  test "only the owner changes the list", %{scope: scope, owner: owner, trip: trip} do
    item = add(scope, trip, %{})
    {reader, _} = reader_fixture(owner)
    rscope = Scope.for_user(reader)

    assert {:error, :forbidden} = Trips.add_checklist_item(rscope, trip, %{label: "x"})
    assert {:error, :forbidden} = Trips.update_checklist_item(rscope, item, %{label: "x"})
    assert {:error, :forbidden} = Trips.tick_checklist_item(rscope, item, true)
    assert {:error, :forbidden} = Trips.remove_checklist_item(rscope, item)
    assert {:error, :forbidden} = Trips.restore_checklist_item(rscope, item)
    assert [%{label: "Item", done: false, removed_at: nil}] = reload(scope, trip).checklist_items
  end

  describe "an item" do
    test "has a text and a category, and an optional deadline", %{scope: scope, trip: trip} do
      assert {:error, cs} = Trips.add_checklist_item(scope, trip, %{label: " ", category: ""})
      assert %{label: ["can't be blank"], category: ["can't be blank"]} = errors_on(cs)

      assert %{deadline: nil} =
               add(scope, trip, %{label: " Renovar documento de Pessoa Teste ", category: "Docs"})

      assert [%{label: "Renovar documento de Pessoa Teste"}] = reload(scope, trip).checklist_items
    end

    test "needs what its deadline counts from", %{scope: scope, trip: trip} do
      for {attrs, field} <- [
            {%{deadline: "date"}, :date},
            {%{deadline: "departure"}, :days_before},
            {%{deadline: "day", days_before: 1}, :day_id},
            {%{deadline: "someday"}, :deadline}
          ] do
        assert {:error, cs} =
                 Trips.add_checklist_item(
                   scope,
                   trip,
                   Map.merge(%{label: "x", category: "y"}, attrs)
                 )

        assert Map.has_key?(errors_on(cs), field), inspect({attrs, errors_on(cs)})
      end
    end

    test "a window opens no later than its deadline, and days are 0 to 730",
         %{scope: scope, trip: trip} do
      base = %{label: "x", category: "y"}

      assert {:error, cs} =
               Trips.add_checklist_item(
                 scope,
                 trip,
                 Map.merge(base, %{deadline: "date", date: "2030-03-10", from_date: "2030-03-11"})
               )

      assert %{from_date: ["must not be after the deadline"]} = errors_on(cs)

      assert {:error, cs} =
               Trips.add_checklist_item(
                 scope,
                 trip,
                 Map.merge(base, %{deadline: "departure", days_before: 20, from_days_before: 3})
               )

      assert %{from_days_before: ["must not be after the deadline"]} = errors_on(cs)

      assert {:error, cs} =
               Trips.add_checklist_item(
                 scope,
                 trip,
                 Map.merge(base, %{deadline: "departure", days_before: 731})
               )

      assert %{days_before: [_]} = errors_on(cs)
    end

    test "keeps only the fields of its kind of deadline", %{scope: scope, trip: trip} do
      item =
        add(scope, trip, %{
          deadline: "departure",
          days_before: 5,
          date: "2030-03-01",
          day_id: day(trip, 1).id
        })

      assert %{date: nil, day_id: nil, days_before: 5} = item

      {:ok, item} = Trips.update_checklist_item(scope, item, %{deadline: ""})
      assert %{deadline: nil, days_before: nil} = item
    end

    test "cannot count from a day of another trip", %{scope: scope, trip: trip} do
      other = trip_fixture(scope)
      {:ok, other_day} = Trips.add_day(scope, other)

      assert {:error, cs} =
               Trips.add_checklist_item(scope, trip, %{
                 label: "x",
                 category: "y",
                 deadline: "day",
                 days_before: 1,
                 day_id: other_day.id
               })

      assert %{day_id: ["is not a day of this trip"]} = errors_on(cs)
    end
  end

  describe "deadlines follow the plan" do
    test "an exact date, a window of dates", %{scope: scope, trip: trip} do
      item = add(scope, trip, %{deadline: "date", date: "2030-03-10", from_date: "2030-03-01"})
      assert due(scope, trip, item) == {~D[2030-03-01], ~D[2030-03-10]}
    end

    test "days before departure move with the departure", %{scope: scope, trip: trip} do
      item = add(scope, trip, %{deadline: "departure", days_before: 30, from_days_before: 60})
      assert due(scope, trip, item) == {~D[2030-01-20], ~D[2030-02-19]}

      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: "2030-04-01"})
      assert due(scope, trip, item) == {~D[2030-01-31], ~D[2030-03-02]}

      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: nil})
      assert due(scope, trip, item) == :no_departure
    end

    test "days before a trip day follow that day when days move, and its removal keeps the item",
         %{scope: scope, trip: trip} do
      # Day 3 is 2030-03-23; "between 20 and 3 days before it".
      item =
        add(scope, trip, %{
          deadline: "day",
          day_id: day(trip, 3).id,
          days_before: 3,
          from_days_before: 20
        })

      assert due(scope, trip, item) == {~D[2030-03-03], ~D[2030-03-20]}

      # Moving the departure moves it.
      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: "2030-03-22"})
      assert due(scope, trip, item) == {~D[2030-03-04], ~D[2030-03-21]}

      # Removing an earlier day makes it day 2, a day sooner.
      {:ok, _} = Trips.delete_item(scope, day(trip, 1))
      assert due(scope, trip, item) == {~D[2030-03-03], ~D[2030-03-20]}

      # Adding a day before it makes it later again.
      {:ok, added} = Trips.add_day(scope, trip)
      :ok = Trips.move_item(scope, added, 1)
      assert due(scope, trip, item) == {~D[2030-03-04], ~D[2030-03-21]}

      # Removing its own day keeps the item, which says so.
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :day, item.day_id))
      assert due(scope, trip, item) == :day_removed

      assert [%{id: id, label: "Item", day_id: nil, deadline: "day"}] =
               reload(scope, trip).checklist_items

      assert id == item.id
    end
  end

  describe "the list" do
    test "overdue and due within 7 days first, done last; n of m done", %{
      scope: scope,
      trip: trip
    } do
      later = add(scope, trip, %{label: "later", deadline: "date", date: "2030-03-15"})
      none = add(scope, trip, %{label: "none"})
      soon = add(scope, trip, %{label: "soon", deadline: "departure", days_before: 14})
      overdue = add(scope, trip, %{label: "overdue", deadline: "date", date: "2030-02-28"})
      today = add(scope, trip, %{label: "today", deadline: "date", date: "2030-03-01"})
      done = add(scope, trip, %{label: "done", deadline: "date", date: "2030-02-01"})
      {:ok, _} = Trips.tick_checklist_item(scope, done, true)

      list = Trips.checklist(reload(scope, trip), @now)

      assert Enum.map(list.items, fn {item, _due, status} -> {item.id, status} end) == [
               {overdue.id, :overdue},
               {today.id, :soon},
               {soon.id, :soon},
               {later.id, :later},
               {none.id, :undated},
               {done.id, :done}
             ]

      assert %{done: 1, total: 6, removed: []} = list
    end

    test "today is the trip's date", %{scope: scope, trip: trip} do
      {:ok, trip} = Trips.update_trip(scope, trip, %{time_zone: "Pacific/Kiritimati"})
      item = add(scope, trip, %{deadline: "date", date: "2030-03-01"})

      # 12:00 UTC is already 2 March at UTC+14.
      assert [{%{id: id}, _, :overdue}] = Trips.checklist(reload(scope, trip), @now).items
      assert id == item.id
    end

    test "a removed item leaves the list and the counts, and comes back as it was",
         %{scope: scope, trip: trip} do
      kept = add(scope, trip, %{label: "kept"})
      item = add(scope, trip, %{label: "removed", deadline: "departure", days_before: 2})
      {:ok, _} = Trips.tick_checklist_item(scope, item, true)
      {:ok, _} = Trips.remove_checklist_item(scope, item)

      list = Trips.checklist(reload(scope, trip), @now)
      assert [{%{id: id}, _, :undated}] = list.items
      assert id == kept.id
      assert %{done: 0, total: 1, removed: [%{label: "removed"}]} = list

      {:ok, _} = Trips.restore_checklist_item(scope, item)
      list = Trips.checklist(reload(scope, trip), @now)
      assert %{done: 1, total: 2, removed: []} = list

      assert [_, {%{label: "removed", done: true, days_before: 2}, {nil, ~D[2030-03-19]}, :done}] =
               list.items
    end
  end

  describe "export and import" do
    defp with_list(scope, trip) do
      add(scope, trip, %{
        label: "Renovar documento de Pessoa Teste",
        category: "Documentos",
        deadline: "departure",
        days_before: 60,
        from_days_before: 120
      })

      add(scope, trip, %{category: "Seguro", deadline: "date", date: "2030-02-15"})

      add(scope, trip, %{
        category: "Pet",
        deadline: "day",
        day_id: day(trip, 2).id,
        days_before: 3,
        from_days_before: 20
      })

      done = add(scope, trip, %{label: "Feito", category: "Carro"})
      {:ok, _} = Trips.tick_checklist_item(scope, done, true)
      gone = add(scope, trip, %{label: "Removido"})
      {:ok, _} = Trips.remove_checklist_item(scope, gone)
      reload(scope, trip)
    end

    test "the list goes out and comes back as it was", %{scope: scope, trip: trip} do
      export = Trips.export_trip(with_list(scope, trip))

      assert [
               %{
                 "name" => "Before departure",
                 "applies_to" => "before_departure",
                 "items" => [
                   %{
                     "label" => "Renovar documento de Pessoa Teste",
                     "category" => "Documentos",
                     "deadline" => %{
                       "from" => %{"days_before" => 120},
                       "until" => %{"days_before" => 60}
                     }
                   },
                   %{"deadline" => %{"until" => %{"date" => "2030-02-15"}}},
                   %{
                     "deadline" => %{
                       "from" => %{"days_before" => 20, "day" => 2},
                       "until" => %{"days_before" => 3, "day" => 2}
                     }
                   },
                   %{"label" => "Feito", "done" => true} = no_deadline
                 ]
               }
             ] = export["trip"]["checklist_templates"]

      refute Map.has_key?(no_deadline, "deadline")

      assert {:ok, imported} = Trips.import_trip(scope, export)

      assert Trips.export_trip(imported)["trip"]["checklist_templates"] ==
               export["trip"]["checklist_templates"]

      day2_id = day(imported, 2).id

      assert [_, _, %{deadline: "day", day_id: ^day2_id}, %{done: true}] =
               imported.checklist_items
    end

    test "an item whose day was removed goes out without a deadline", %{scope: scope, trip: trip} do
      add(scope, trip, %{
        label: "Sem dia",
        deadline: "day",
        day_id: day(trip, 3).id,
        days_before: 1
      })

      {:ok, _} = Trips.delete_item(scope, day(trip, 3))

      assert [%{"items" => [%{"label" => "Sem dia"} = item]}] =
               Trips.export_trip(reload(scope, trip))["trip"]["checklist_templates"]

      refute Map.has_key?(item, "deadline")
    end

    test "a trip without a list exports none", %{trip: trip} do
      assert Trips.export_trip(trip)["trip"]["checklist_templates"] == []
    end

    defp list_export(trip, items, more \\ []) do
      Map.update!(Trips.export_trip(trip), "trip", fn data ->
        Map.put(
          data,
          "checklist_templates",
          [%{"name" => "Antes", "applies_to" => "before_departure", "items" => items} | more]
        )
      end)
    end

    defp item(deadline), do: %{"label" => "x", "category" => "y", "deadline" => deadline}

    test "refuses what the schema cannot say, storing nothing", %{scope: scope, trip: trip} do
      cases = [
        {[item(%{"until" => %{"days_before" => 1, "day" => 9}})],
         "#/trip/checklist_templates/0/items/0/deadline/until/day: there is no day 9"},
        {[item(%{"from" => %{"date" => "2030-01-01"}, "until" => %{"days_before" => 1}})],
         "#/trip/checklist_templates/0/items/0/deadline/from: must count from the same as until (a date, the departure or the same day)"},
        {[
           item(%{
             "from" => %{"days_before" => 5, "day" => 1},
             "until" => %{"days_before" => 1, "day" => 2}
           })
         ],
         "#/trip/checklist_templates/0/items/0/deadline/from: must count from the same as until (a date, the departure or the same day)"},
        {[item(%{"from" => %{"days_before" => 1}, "until" => %{"days_before" => 5}})],
         "#/trip/checklist_templates/0/items/0/deadline/from: is after until"},
        {[item(%{"from" => %{"date" => "2030-01-02"}, "until" => %{"date" => "2030-01-01"}})],
         "#/trip/checklist_templates/0/items/0/deadline/from: is after until"},
        {[%{"label" => "x", "category" => "y", "auto_check" => "fuel_pct"}],
         "#/trip/checklist_templates/0/items/0/auto_check: this server does not import it; measured items come from its own templates"},
        {[%{"label" => String.duplicate("x", 201), "category" => "y"}],
         "#/trip/checklist_templates/0/items/0/label: should be at most 200 character(s)"}
      ]

      for {items, problem} <- cases do
        assert {:error, [^problem]} = Trips.import_trip(scope, list_export(trip, items))
      end

      second = %{"name" => "Outra", "applies_to" => "before_departure", "items" => []}

      assert {:error, ["#/trip/checklist_templates/1: a trip has one before_departure list"]} =
               Trips.import_trip(scope, list_export(trip, [], [second]))

      assert length(Trips.list_trips(scope)) == 1
      assert Repo.aggregate(ChecklistItem, :count) == 0
      assert Repo.aggregate(Trip, :count) == 1
    end
  end
end
