defmodule Overlander.Trips.HolidaysTest do
  @moduledoc """
  The trip's holiday calendar and the countries a border day names (#121):
  kept by the owner, in the history, exported and imported. Made-up countries
  and holidays only.
  """
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Trip, as: TripContract
  alias Overlander.Trips
  alias Overlander.Trips.{BorderWait, Holiday}

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-03-11]})
    for _ <- 1..2, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, owner: owner, trip: Trips.get_trip(scope, trip.id)}
  end

  @holiday %{
    country: " País B ",
    kind: "public",
    name: " Feriado Teste ",
    starts_on: ~D[2030-03-12]
  }

  test "adds, edits and removes holidays, each in the history, and undoes a removal",
       %{scope: scope, trip: trip} do
    assert {:ok, %Holiday{country: "País B", name: "Feriado Teste", ends_on: nil} = holiday} =
             Trips.add_holiday(scope, trip, @holiday)

    assert {:ok, _} =
             Trips.add_holiday(scope, trip, %{
               country: "País A",
               kind: "school",
               name: "Férias Teste",
               starts_on: ~D[2030-03-01],
               ends_on: ~D[2030-03-31]
             })

    # In order of their start.
    assert ["Férias Teste", "Feriado Teste"] =
             Enum.map(Trips.get_trip(scope, trip.id).holidays, & &1.name)

    assert {:ok, holiday} = Trips.update_item(scope, holiday, %{ends_on: ~D[2030-03-13]})
    {:ok, _} = Trips.delete_item(scope, holiday)

    [removed, edited | _] = Trips.list_changes(scope, trip)
    assert %{item_type: "holiday", action: "removed", label: "Feriado Teste"} = removed
    assert %{action: "edited", diff: %{"ends_on" => [nil, "2030-03-13"]}} = edited

    assert {:ok, _} = Trips.undo_change(scope, removed)

    assert [%{name: "Feriado Teste", ends_on: ~D[2030-03-13]}] =
             Enum.filter(Trips.get_trip(scope, trip.id).holidays, &(&1.kind == "public"))
  end

  test "refuses a period that ends before it starts, or lasts more than a year",
       %{scope: scope, trip: trip} do
    assert {:error, changeset} =
             Trips.add_holiday(scope, trip, Map.put(@holiday, :ends_on, ~D[2030-03-11]))

    assert %{ends_on: ["must not be before the start"]} = errors_on(changeset)

    assert {:error, changeset} =
             Trips.add_holiday(scope, trip, Map.put(@holiday, :ends_on, ~D[2031-03-13]))

    assert %{ends_on: ["must be within a year of the start"]} = errors_on(changeset)

    assert {:error, changeset} = Trips.add_holiday(scope, trip, %{kind: "bank"})

    assert %{country: [_], name: [_], starts_on: [_], kind: ["is invalid"]} =
             errors_on(changeset)
  end

  test "only the owner keeps the calendar", %{scope: scope, owner: owner, trip: trip} do
    {:ok, holiday} = Trips.add_holiday(scope, trip, @holiday)
    {reader, _} = reader_fixture(owner)
    reader = Scope.for_user(reader)

    assert {:error, :forbidden} = Trips.add_holiday(reader, trip, @holiday)
    assert {:error, :forbidden} = Trips.update_item(reader, holiday, %{name: "Outro"})
    assert {:error, :forbidden} = Trips.delete_item(reader, holiday)
  end

  test "the border day's countries and the calendar's checked date are the owner's edits",
       %{scope: scope, trip: trip} do
    [_, day2] = trip.days

    {:ok, _} =
      Trips.update_item(scope, day2, %{
        is_border_day: true,
        leaving_country: " País A ",
        entering_country: "País B"
      })

    {:ok, _} = Trips.update_trip(scope, trip, %{holidays_checked_on: ~D[2026-11-20]})
    {:ok, _} = Trips.add_holiday(scope, trip, @holiday)

    trip = Trips.get_trip(scope, trip.id)
    assert trip.holidays_checked_on == ~D[2026-11-20]
    assert %{leaving_country: "País A", entering_country: "País B"} = Enum.at(trip.days, 1)

    # Day 2 is Tue 12, a public holiday in País B.
    assert %{level: :long, reasons: [{:holiday, "País B", "Feriado Teste"}]} =
             BorderWait.days(trip)[day2.id]

    # Moving the departure moves the estimate.
    {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: ~D[2030-03-12]})

    assert %{level: :medium, reasons: [{:day_after, "País B", "Feriado Teste"}]} =
             BorderWait.days(Trips.get_trip(scope, trip.id))[day2.id]

    edits = for c <- Trips.list_changes(scope, trip), c.action == "edited", do: c.diff

    assert %{"leaving_country" => [nil, "País A"], "entering_country" => [nil, "País B"]} =
             Enum.find(edits, &Map.has_key?(&1, "leaving_country"))

    assert Enum.any?(edits, &(&1["holidays_checked_on"] == [nil, "2026-11-20"]))
  end

  test "the calendar and the border day's countries go out in the export and come back",
       %{scope: scope, trip: trip} do
    [_, day2] = trip.days
    {:ok, _} = Trips.update_item(scope, day2, %{is_border_day: true, entering_country: "País B"})
    {:ok, _} = Trips.update_trip(scope, trip, %{holidays_checked_on: ~D[2026-11-20]})
    {:ok, _} = Trips.add_holiday(scope, trip, Map.put(@holiday, :ends_on, ~D[2030-03-13]))

    export = Trips.export_trip(Trips.get_trip(scope, trip.id))
    assert {:ok, _} = TripContract.validate(export)
    assert export["trip"]["holidays_checked_on"] == "2026-11-20"

    assert export["trip"]["holidays"] == [
             %{
               "country" => "País B",
               "kind" => "public",
               "name" => "Feriado Teste",
               "starts_on" => "2030-03-12",
               "ends_on" => "2030-03-13"
             }
           ]

    assert [day1, %{"entering_country" => "País B"} = exported2] = export["trip"]["days"]
    refute Map.has_key?(day1, "entering_country")
    refute Map.has_key?(exported2, "leaving_country")

    assert {:ok, imported} = Trips.import_trip(scope, export)
    assert imported.holidays_checked_on == ~D[2026-11-20]
    assert [%Holiday{country: "País B", ends_on: ~D[2030-03-13]}] = imported.holidays
    assert %{entering_country: "País B", leaving_country: nil} = Enum.at(imported.days, 1)
    assert Trips.export_trip(imported)["trip"]["holidays"] == export["trip"]["holidays"]
  end

  test "an import whose holiday ends before it starts is refused with nothing stored",
       %{scope: scope, trip: trip} do
    export = Trips.export_trip(trip)

    export =
      put_in(export, ["trip", "holidays"], [
        %{
          "country" => "País A",
          "kind" => "school",
          "name" => "Férias Teste",
          "starts_on" => "2030-03-10",
          "ends_on" => "2030-03-01"
        }
      ])

    count = length(Trips.list_trips(scope))
    assert {:error, [problem]} = Trips.import_trip(scope, export)
    assert problem =~ "holidays"
    assert problem =~ "ends_on"
    assert length(Trips.list_trips(scope)) == count
  end
end
