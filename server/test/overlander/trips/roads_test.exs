defmodule Overlander.Trips.RoadsTest do
  @moduledoc "The roads each day uses (#122). Made-up roads and example.com sources only."
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Trips
  alias Overlander.Trips.Road

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    for _ <- 1..2, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, owner: owner, trip: Trips.get_trip(scope, trip.id)}
  end

  defp add(scope, day, attrs) do
    {:ok, road} =
      Trips.add_road(scope, day, Map.merge(%{name: "Rodovia Teste", state: "fine"}, attrs))

    road
  end

  defp roads(scope, trip, position \\ 1),
    do: Enum.find(Trips.get_trip(scope, trip.id).days, &(&1.position == position)).roads

  defp names(roads), do: Enum.map(roads, &{&1.name, &1.position})

  test "adds roads to a day in order, reorders, edits and removes them", %{
    scope: scope,
    trip: trip
  } do
    [day | _] = trip.days

    one =
      add(scope, day, %{
        name: "  Rodovia Teste 1 ",
        distance_km: "182.5",
        dual_carriageway_pct: "60",
        toll: "2 praças",
        operator: "Concessionária Teste",
        surface: "asfalto",
        state: "attention",
        notes: "Obras perto do km 10.",
        sources: "https://example.com/rodovia-teste-1\n  http://estradas.example.com/boletim \n",
        checked_on: "2026-11-20"
      })

    assert %Road{
             name: "Rodovia Teste 1",
             distance_km: 182.5,
             dual_carriageway_pct: 60,
             sources: [
               "https://example.com/rodovia-teste-1",
               "http://estradas.example.com/boletim"
             ],
             checked_on: ~D[2026-11-20]
           } = one

    two = add(scope, day, %{name: "Rodovia Teste 2"})
    three = add(scope, day, %{name: "Rodovia Teste 3"})

    assert names(roads(scope, trip)) == [
             {"Rodovia Teste 1", 1},
             {"Rodovia Teste 2", 2},
             {"Rodovia Teste 3", 3}
           ]

    assert :ok = Trips.move_item(scope, three, 1)

    assert names(roads(scope, trip)) == [
             {"Rodovia Teste 3", 1},
             {"Rodovia Teste 1", 2},
             {"Rodovia Teste 2", 3}
           ]

    assert {:ok, %Road{state: "risk", sources: []}} =
             Trips.update_item(scope, Trips.get_item(trip, :road, two.id), %{
               state: "risk",
               sources: ""
             })

    assert {:ok, _} = Trips.delete_item(scope, Trips.get_item(trip, :road, one.id))
    assert names(roads(scope, trip)) == [{"Rodovia Teste 3", 1}, {"Rodovia Teste 2", 2}]

    # A day's roads go with it.
    assert {:ok, _} = Trips.delete_item(scope, day)
    assert Repo.aggregate(Road, :count) == 0
  end

  test "refuses what is not a road", %{scope: scope, trip: trip} do
    [day | _] = trip.days

    assert {:error, changeset} =
             Trips.add_road(scope, day, %{
               name: "",
               state: "closed",
               distance_km: "0",
               dual_carriageway_pct: "120",
               sources: "https://example.com/ok javascript:alert(1)",
               checked_on: Date.to_iso8601(Date.add(Date.utc_today(), 5))
             })

    assert %{
             name: ["can't be blank"],
             state: ["is invalid"],
             distance_km: ["must be greater than 0"],
             dual_carriageway_pct: ["must be less than or equal to 100"],
             sources: ["must be a link starting with https:// or http://"],
             checked_on: ["must not be in the future"]
           } = errors_on(changeset)

    too_many = Enum.map_join(1..11, " ", &"https://example.com/#{&1}")

    assert {:error, changeset} =
             Trips.add_road(scope, day, %{name: "R", state: "fine", sources: too_many})

    assert %{sources: ["should have at most 10 item(s)"]} = errors_on(changeset)

    long = "https://example.com/" <> String.duplicate("x", 2000)

    assert {:error, changeset} =
             Trips.add_road(scope, day, %{name: "R", state: "fine", sources: long})

    assert %{sources: ["should be at most 2000 character(s)"]} = errors_on(changeset)
    assert Repo.aggregate(Road, :count) == 0
  end

  test "only the owner changes roads, and only the trip's own are found", %{
    scope: scope,
    owner: owner,
    trip: trip
  } do
    [day | _] = trip.days
    road = add(scope, day, %{})
    {reader, _} = reader_fixture(owner)
    reader = Scope.for_user(reader)

    assert {:error, :forbidden} = Trips.add_road(reader, day, %{name: "R", state: "fine"})
    assert {:error, :forbidden} = Trips.update_item(reader, road, %{name: "Outra"})
    assert {:error, :forbidden} = Trips.move_item(reader, road, 1)
    assert {:error, :forbidden} = Trips.delete_item(reader, road)

    other = trip_fixture(scope)
    assert Trips.get_item(other, :road, road.id) == nil
    assert %Road{} = Trips.get_item(trip, :road, road.id)
  end

  test "a day's worst state: risk, then attention, then no recent data, then fine" do
    worst = fn states -> Road.worst(Enum.map(states, &%Road{state: &1})) end

    assert worst.([]) == nil
    assert worst.(["fine", "fine"]) == "fine"
    assert worst.(["fine", "no_recent_data"]) == "no_recent_data"
    assert worst.(["no_recent_data", "attention", "fine"]) == "attention"
    assert worst.(["attention", "risk", "no_recent_data"]) == "risk"
  end

  test "a road is checked again once its information is older than the trip's limit" do
    today = ~D[2026-06-30]

    refute Road.check_again?(%Road{checked_on: ~D[2026-05-31]}, 30, today)
    assert Road.check_again?(%Road{checked_on: ~D[2026-05-30]}, 30, today)
    assert Road.check_again?(%Road{checked_on: nil}, 30, today)
    refute Road.check_again?(%Road{checked_on: ~D[2026-06-01]}, 30, today)
  end

  test "the day before a day, its roads to check again", %{scope: scope, trip: trip} do
    [_day1, day2] = trip.days
    add(scope, day2, %{checked_on: "2026-04-01"})
    add(scope, day2, %{})
    add(scope, day2, %{checked_on: "2026-05-05"})
    # 30 days old today, 31 on the day it is driven.
    add(scope, day2, %{checked_on: "2026-04-10"})
    trip = Trips.get_trip(scope, trip.id)

    # Day 2 is 2026-05-11. The limit is 30 days by default.
    assert {%{id: id}, 3} = Trips.road_reminder(trip, ~D[2026-05-10])
    assert id == day2.id
    assert Trips.road_reminder(trip, ~D[2026-05-09]) == nil
    assert Trips.road_reminder(trip, ~D[2026-05-11]) == nil

    {:ok, trip} = Trips.update_trip(scope, trip, %{road_check_days: 60})
    trip = Trips.get_trip(scope, trip.id)
    assert {_, 1} = Trips.road_reminder(trip, ~D[2026-05-10])

    {:ok, trip} = Trips.update_trip(scope, trip, %{departure_date: nil})
    assert Trips.road_reminder(Trips.get_trip(scope, trip.id), ~D[2026-05-10]) == nil
  end

  test "the limit is the owner's, from 1 to 365 days", %{scope: scope, trip: trip} do
    assert trip.road_check_days == 30
    assert {:ok, %{road_check_days: 7}} = Trips.update_trip(scope, trip, %{road_check_days: "7"})
    assert {:error, changeset} = Trips.update_trip(scope, trip, %{road_check_days: "0"})
    assert %{road_check_days: [_]} = errors_on(changeset)
    # Left blank, Ecto casts it to the default.
    assert {:ok, %{road_check_days: 30}} = Trips.update_trip(scope, trip, %{road_check_days: ""})
  end

  describe "export and import" do
    test "carries the roads in order and the limit", %{scope: scope, trip: trip} do
      [day1, _] = trip.days

      add(scope, day1, %{
        name: "Rodovia Teste 1",
        distance_km: "182.5",
        dual_carriageway_pct: "60",
        toll: "2 praças",
        operator: "Concessionária Teste",
        surface: "asfalto",
        state: "attention",
        notes: "Obras",
        sources: "https://example.com/r1",
        checked_on: "2026-11-20"
      })

      add(scope, day1, %{name: "Rodovia Teste 2", state: "risk"})
      {:ok, trip} = Trips.update_trip(scope, trip, %{road_check_days: 14})
      export = Trips.export_trip(Trips.get_trip(scope, trip.id))

      assert %{"road_check_days" => 14, "days" => [%{"roads" => roads}, day2]} = export["trip"]
      refute Map.has_key?(day2, "roads")

      assert [
               %{
                 "name" => "Rodovia Teste 1",
                 "distance_km" => 182.5,
                 "dual_carriageway_pct" => 60,
                 "toll" => "2 praças",
                 "operator" => "Concessionária Teste",
                 "surface" => "asfalto",
                 "state" => "attention",
                 "notes" => "Obras",
                 "sources" => ["https://example.com/r1"],
                 "checked_on" => "2026-11-20"
               },
               %{"name" => "Rodovia Teste 2", "state" => "risk"} = bare
             ] = roads

      assert map_size(bare) == 2

      assert {:ok, imported} = Trips.import_trip(scope, export)
      assert imported.road_check_days == 14

      assert [%{roads: [%{name: "Rodovia Teste 1", position: 1}, %{position: 2}]}, _] =
               imported.days

      drop = &Map.update!(&1, "trip", fn t -> Map.drop(t, ~w(state started_at finished_at)) end)
      assert drop.(Trips.export_trip(imported)) == drop.(export)
    end

    test "still reads a 0.7.0 file, with no roads and the default limit", %{
      scope: scope,
      trip: trip
    } do
      old =
        trip
        |> Trips.export_trip()
        |> Map.put("schema_version", "0.7.0")
        |> Map.update!("trip", &Map.delete(&1, "road_check_days"))

      assert {:ok, imported} = Trips.import_trip(scope, old)
      assert imported.road_check_days == 30
      assert [%{roads: []}, %{roads: []}] = imported.days
    end

    test "refuses a source that is not a web link, with nothing stored", %{
      scope: scope,
      trip: trip
    } do
      export =
        Map.update!(Trips.export_trip(trip), "trip", fn data ->
          put_in(data, ["days", Access.at(1), "roads"], [
            %{
              "name" => "Rodovia Teste 1",
              "state" => "fine",
              "sources" => ["javascript:alert(1)"]
            }
          ])
        end)

      assert {:error, [problem]} = Trips.import_trip(scope, export)
      assert problem =~ "#/trip/days/1/roads/0/sources/0: "

      assert length(Trips.list_trips(scope)) == 1
    end
  end
end
