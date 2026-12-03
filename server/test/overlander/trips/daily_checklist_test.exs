defmodule Overlander.Trips.DailyChecklistTest do
  @moduledoc "The daily lists and the trip \"Today\" is about (#29, ADR 0017). Made-up data only."
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Telemetry.Reading
  alias Overlander.Trips

  @now ~U[2030-03-02 12:00:00Z]
  @every_day 7
  @fuel "Tank at least half full"
  @water "Water and snacks in the car"
  @border_documents "Documents the border requires at hand"

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-03-01]})
    {:ok, _} = Trips.add_day(scope, trip)
    {:ok, _} = Trips.add_day(scope, trip, %{is_border_day: true})
    %{scope: scope, owner: owner, trip: Trips.get_trip(scope, trip.id)}
  end

  defp day(trip, position), do: Enum.find(trip.days, &(&1.position == position))
  defp reload(scope, trip), do: Trips.get_trip(scope, trip.id)
  defp item(list, label), do: Enum.find(list.items, &(&1.label == label))

  defp reading(source, data, seconds_ago),
    do: %Reading{source: source, data: data, ts: DateTime.add(@now, -seconds_ago, :second)}

  describe "the list of a day" do
    test "every day's items, then a border day's; the pet's only with a pet", %{
      scope: scope,
      trip: trip
    } do
      plain = Trips.daily_checklist(trip, day(trip, 1), nil, @now)
      assert %{total: @every_day, done: 0} = plain
      refute item(plain, @border_documents)

      border = Trips.daily_checklist(trip, day(trip, 2), nil, @now)
      assert border.total == @every_day + 4
      assert %{category: "Documents", done: false} = item(border, @border_documents)

      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "pet", name: "Pet Teste"})
      trip = reload(scope, trip)
      assert Trips.daily_checklist(trip, day(trip, 1), nil, @now).total == @every_day + 1
    end

    test "is ticked per day, and only by the owner", %{scope: scope, owner: owner, trip: trip} do
      assert {:ok, _} = Trips.tick_daily_item(scope, trip, day(trip, 1), @water, true)

      assert %{done: true, ticked: true} =
               item(Trips.daily_checklist(trip, day(trip, 1), nil), @water)

      assert %{done: false} = item(Trips.daily_checklist(trip, day(trip, 2), nil), @water)

      assert {:ok, _} = Trips.tick_daily_item(scope, trip, day(trip, 1), @water, false)
      assert %{done: false} = item(Trips.daily_checklist(trip, day(trip, 1), nil), @water)

      {reader, _} = reader_fixture(owner)

      assert {:error, :forbidden} =
               Trips.tick_daily_item(Scope.for_user(reader), trip, day(trip, 1), @water, true)
    end

    test "refuses a label that is not on that day's list", %{scope: scope, trip: trip} do
      assert {:error, :not_on_list} =
               Trips.tick_daily_item(scope, trip, day(trip, 1), @border_documents, true)

      assert {:error, :not_on_list} = Trips.tick_daily_item(scope, trip, day(trip, 1), "x", true)
      assert {:ok, _} = Trips.tick_daily_item(scope, trip, day(trip, 2), @border_documents, true)
    end

    test "is apart from the before-departure list and the export", %{scope: scope, trip: trip} do
      {:ok, _} = Trips.tick_daily_item(scope, trip, day(trip, 1), @water, true)
      trip = reload(scope, trip)

      assert trip.checklist_items == []
      assert %{total: 0} = Trips.checklist(trip, @now)
      assert Trips.export_trip(trip)["trip"]["checklist_templates"] == []
    end

    test "goes with its day", %{scope: scope, trip: trip} do
      {:ok, _} = Trips.tick_daily_item(scope, trip, day(trip, 1), @water, true)
      {:ok, _} = Trips.delete_item(scope, day(trip, 1))

      assert Repo.aggregate(Overlander.Trips.ChecklistItem, :count) == 0

      # A page still showing the removed day: an error, not a crash.
      assert {:error, %Ecto.Changeset{}} =
               Trips.tick_daily_item(scope, trip, day(trip, 1), @water, true)
    end

    test "a tick is out of reach of the before-departure editor", %{scope: scope, trip: trip} do
      {:ok, tick} = Trips.tick_daily_item(scope, trip, day(trip, 1), @water, true)
      assert Trips.get_item(trip, :checklist_item, tick.id) == nil
    end
  end

  describe "measured items" do
    test "tick themselves from a fresh reading that reaches the minimum, today only", %{
      trip: trip
    } do
      day = day(trip, 1)
      fuel = fn latest -> item(Trips.daily_checklist(trip, day, latest, @now), @fuel) end

      assert %{done: true, measure: {:met, 62}} =
               fuel.(%{"obd" => reading("obd", %{"fuel_pct" => 62}, 5)})

      assert %{done: false, measure: {:short, 40.5}} =
               fuel.(%{"obd" => reading("obd", %{"fuel_pct" => 40.5}, 5)})

      # Stale (the default limit is 60 s), without the field, or no reading.
      assert %{done: false, measure: :no_reading} =
               fuel.(%{"obd" => reading("obd", %{"fuel_pct" => 62}, 600)})

      assert %{measure: :no_reading} = fuel.(%{"obd" => reading("obd", %{"speed_kmh" => 9}, 5)})
      assert %{measure: :no_reading} = fuel.(%{})
      assert %{done: false, measure: :not_today} = fuel.(nil)

      assert %{measure: nil} = item(Trips.daily_checklist(trip, day, %{}, @now), @water)
    end

    test "below the minimum can still be ticked by hand", %{scope: scope, trip: trip} do
      day = day(trip, 1)
      {:ok, _} = Trips.tick_daily_item(scope, trip, day, @fuel, true)
      latest = %{"obd" => reading("obd", %{"fuel_pct" => 20}, 5)}

      assert %{done: true, ticked: true, measure: {:short, 20}} =
               item(Trips.daily_checklist(trip, day, latest, @now), @fuel)
    end
  end

  describe "the current trip" do
    test "is the one in progress, else the planned one that departs first, else none", %{
      scope: scope,
      trip: trip
    } do
      later = trip_fixture(scope, %{name: "Depois", departure_date: ~D[2031-01-01]})
      _undecided = trip_fixture(scope, %{name: "Sem data"})

      assert Trips.current_trip(scope).id == trip.id

      {:ok, _} = Trips.start_trip(scope, later)
      assert %{id: id, days: [], travellers: []} = Trips.current_trip(scope)
      assert id == later.id
    end

    test "is nil without trips", %{owner: owner} do
      Repo.delete_all(Overlander.Trips.Trip)
      assert Trips.current_trip(Scope.for_user(owner)) == nil
    end
  end
end
