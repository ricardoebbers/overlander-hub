defmodule Overlander.TripsTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Trips
  alias Overlander.Trips.{Day, Stop, Trip}

  setup do
    {owner, _} = owner_fixture()
    %{scope: Scope.for_user(owner), owner: owner}
  end

  defp positions(items), do: Enum.map(items, &{&1.title || &1.name, &1.position})

  defp days(scope, trip), do: Trips.get_trip(scope, trip.id).days

  describe "trips" do
    test "only the owner reads or changes trips", %{scope: scope, owner: owner} do
      trip = trip_fixture(scope)
      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)

      assert Trips.list_trips(rscope) == []
      assert Trips.get_trip(rscope, trip.id) == nil
      assert {:error, :forbidden} = Trips.create_trip(rscope, %{name: "x", time_zone: "Etc/UTC"})
      assert {:error, :forbidden} = Trips.add_day(rscope, trip)
      assert {:error, :forbidden} = Trips.start_trip(rscope, trip)
    end

    test "rejects unknown time zones and blank names", %{scope: scope} do
      assert {:error, cs} = Trips.create_trip(scope, %{name: " ", time_zone: "Mars/Olympus"})
      assert %{name: [_], time_zone: ["is not a known IANA time zone"]} = errors_on(cs)
    end

    test "starts planned, without a departure date", %{scope: scope} do
      trip = trip_fixture(scope)
      assert trip.state == "planned"
      assert Trip.departs_at(trip) == nil
      assert Trip.day_date(trip, 3) == nil
    end
  end

  describe "departure and day dates (AD-10)" do
    test "the departure is local to the trip's time zone" do
      trip = %Trip{
        departure_date: ~D[2026-07-01],
        departure_time: ~T[08:00:00],
        time_zone: "America/Sao_Paulo"
      }

      assert Trip.departs_at(trip) == ~U[2026-07-01 11:00:00Z]
    end

    test "no time means the start of that local day" do
      trip = %Trip{departure_date: ~D[2026-07-01], time_zone: "America/Sao_Paulo"}
      assert Trip.departs_at(trip) == ~U[2026-07-01 03:00:00Z]
    end

    test "a local time skipped by DST resolves to the first valid instant after it" do
      trip = %Trip{
        departure_date: ~D[2026-03-08],
        departure_time: ~T[02:30:00],
        time_zone: "America/New_York"
      }

      assert Trip.departs_at(trip) == ~U[2026-03-08 07:00:00Z]
    end

    test "a repeated local time resolves to its first occurrence" do
      trip = %Trip{
        departure_date: ~D[2026-11-01],
        departure_time: ~T[01:30:00],
        time_zone: "America/New_York"
      }

      assert Trip.departs_at(trip) == ~U[2026-11-01 05:30:00Z]
    end

    test "moving the departure moves every day", %{scope: scope} do
      trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
      for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
      assert Trip.day_date(trip, 3) == ~D[2026-05-12]

      {:ok, moved} = Trips.update_trip(scope, trip, %{departure_date: ~D[2026-06-01]})

      assert Enum.map(1..3, &Trip.day_date(moved, &1)) == [
               ~D[2026-06-01],
               ~D[2026-06-02],
               ~D[2026-06-03]
             ]
    end
  end

  describe "days, legs and stops" do
    setup %{scope: scope} do
      trip = trip_fixture(scope)
      %{trip: trip}
    end

    test "adding appends in order", %{scope: scope, trip: trip} do
      {:ok, d1} = Trips.add_day(scope, trip, %{title: "A"})
      {:ok, d2} = Trips.add_day(scope, trip, %{title: "B"})
      {:ok, leg} = Trips.add_leg(scope, d1, %{name: "Trecho 1"})
      {:ok, s1} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Início", kind: "start"}))
      {:ok, s2} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Fim", kind: "end"}))

      assert {d1.position, d2.position, s1.position, s2.position} == {1, 2, 1, 2}
      assert {s1.lat, s1.lon} == {-30.5, -20.25}

      [loaded_d1, _] = days(scope, trip)
      assert [%{stops: [%{name: "Início"}, %{name: "Fim"}]}] = loaded_d1.legs
    end

    test "moving renumbers siblings and clamps out-of-range targets", %{scope: scope, trip: trip} do
      for t <- ~w(A B C D), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
      [_a, _b, c, _d] = days(scope, trip)

      assert :ok = Trips.move_item(scope, c, 1)
      assert positions(days(scope, trip)) == [{"C", 1}, {"A", 2}, {"B", 3}, {"D", 4}]

      [c, _a, _b, _d] = days(scope, trip)
      assert :ok = Trips.move_item(scope, c, 99)
      assert positions(days(scope, trip)) == [{"A", 1}, {"B", 2}, {"D", 3}, {"C", 4}]

      [a | _] = days(scope, trip)
      assert :ok = Trips.move_item(scope, a, -5)
      assert positions(days(scope, trip)) |> hd() == {"A", 1}
    end

    test "deleting closes the gap and removes what it held", %{scope: scope, trip: trip} do
      for t <- ~w(A B C), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
      [_a, b, _c] = days(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, b, %{name: "x"})
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs())

      assert {:ok, _} = Trips.delete_item(scope, b)
      assert positions(days(scope, trip)) == [{"A", 1}, {"C", 2}]
      assert Repo.aggregate(Stop, :count) == 0
    end

    test "items from another trip are not found", %{scope: scope, trip: trip} do
      other = trip_fixture(scope, %{name: "Outra"})
      {:ok, day} = Trips.add_day(scope, other)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "x"})
      {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs())

      assert Trips.get_item(trip, :day, day.id) == nil
      assert Trips.get_item(trip, :leg, leg.id) == nil
      assert Trips.get_item(trip, :stop, stop.id) == nil
      assert %Day{} = Trips.get_item(other, :day, day.id)
    end

    test "editing a stop keeps or replaces its coordinates", %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "x"})
      {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs())

      assert {:ok, %Stop{name: "Novo", lat: -30.5}} =
               Trips.update_item(scope, stop, %{name: "Novo"})

      assert {:ok, %Stop{lat: 10.0, lon: 20.0}} =
               Trips.update_item(scope, stop, %{coordinates: "10 20"})

      assert {:error, cs} = Trips.update_item(scope, stop, %{coordinates: "nowhere"})
      assert %{coordinates: [_]} = errors_on(cs)
    end
  end

  describe "coordinates" do
    test "parses the formats map apps copy" do
      assert Stop.parse_coordinates("-12.5, -45.25") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates("-12.5,-45.25") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates(" -12.5 -45.25 ") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates("-12.5; -45.25") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates("12, 45") == {:ok, {12.0, 45.0}}
    end

    test "rejects anything else" do
      for bad <- ["", "1", "1, 2, 3", "91, 0", "0, 181", "a, b", "1.2.3, 4", "12,5, 45,25"] do
        assert Stop.parse_coordinates(bad) == :error, "accepted #{inspect(bad)}"
      end
    end
  end

  describe "state (AD-11)" do
    test "start then finish, each only once", %{scope: scope} do
      trip = trip_fixture(scope)
      now = ~U[2026-06-01 10:00:00Z]

      assert {:error, :invalid_state} = Trips.finish_trip(scope, trip, now)

      assert {:ok, %Trip{state: "in_progress", started_at: ^now}} =
               Trips.start_trip(scope, trip, now)

      assert {:error, :invalid_state} = Trips.start_trip(scope, trip, now)
      assert {:ok, %Trip{state: "finished"}} = Trips.finish_trip(scope, trip, now)
    end

    test "start_due_trips starts only planned trips whose departure has passed", %{scope: scope} do
      due =
        trip_fixture(scope, %{
          name: "due",
          departure_date: ~D[2026-06-01],
          departure_time: ~T[08:00:00]
        })

      later = trip_fixture(scope, %{name: "later", departure_date: ~D[2026-06-02]})
      _undated = trip_fixture(scope, %{name: "undated"})

      assert [%Trip{id: id}] = Trips.start_due_trips(~U[2026-06-01 08:00:00Z])
      assert id == due.id
      assert Trips.get_trip(scope, later.id).state == "planned"
      assert Trips.start_due_trips(~U[2026-06-01 09:00:00Z]) == []
    end
  end

  describe "export and import (AD-07)" do
    defp built_trip(scope) do
      trip =
        trip_fixture(scope, %{
          departure_date: ~D[2026-05-10],
          departure_time: ~T[07:30:00]
        })

      {:ok, day1} = Trips.add_day(scope, trip, %{title: "A", notes: "Nota"})
      {:ok, _day2} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, day1, %{name: "Trecho"})
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "X", notes: "Obs"}))
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Y", coordinates: "-31, -21"}))
      {:ok, _} = Trips.start_trip(scope, trip, ~U[2026-05-10 07:30:00Z])
      Trips.get_trip(scope, trip.id)
    end

    defp export_of(trip, changes),
      do: Map.update!(Trips.export_trip(trip), "trip", changes)

    test "an exported trip imports as a new trip with the same content", %{scope: scope} do
      trip = built_trip(scope)
      export = Trips.export_trip(trip)

      assert {:ok, imported} = Trips.import_trip(scope, export)
      assert imported.id != trip.id
      assert Trips.export_trip(imported) == export

      assert [%{title: "A", legs: [%{stops: [%{name: "X", lat: -30.5}, %{name: "Y"}]}]}, _] =
               imported.days

      assert imported.state == "in_progress"
    end

    test "only the owner imports", %{scope: scope, owner: owner} do
      {reader, _} = reader_fixture(owner)
      export = Trips.export_trip(built_trip(scope))
      assert {:error, :forbidden} = Trips.import_trip(Scope.for_user(reader), export)
    end

    test "a field the database refuses stores nothing at all", %{scope: scope} do
      export =
        export_of(built_trip(scope), fn data ->
          put_in(
            data,
            ["days", Access.at(0), "legs", Access.at(0), "stops", Access.at(1), "name"],
            String.duplicate("x", 121)
          )
        end)

      trips_before = length(Trips.list_trips(scope))

      assert {:error, ["#/trip/days/0/legs/0/stops/1/name: should be at most 120 character(s)"]} =
               Trips.import_trip(scope, export)

      assert length(Trips.list_trips(scope)) == trips_before
      assert Repo.aggregate(Stop, :count) == 2
    end

    test "refuses an unknown time zone", %{scope: scope} do
      export = export_of(built_trip(scope), &Map.put(&1, "time_zone", "Mars/Olympus"))

      assert {:error, ["#/trip/time_zone: is not a known IANA time zone"]} =
               Trips.import_trip(scope, export)
    end

    test "refuses sections this server does not store yet, accepts them empty", %{scope: scope} do
      trip = built_trip(scope)

      with_contacts =
        export_of(
          trip,
          &Map.put(&1, "contacts", [%{"name" => "Pessoa Teste", "category" => "vet"}])
        )

      with_lodging =
        export_of(trip, fn data ->
          put_in(data, ["days", Access.at(1), "lodging"], %{
            "name" => "Pousada teste",
            "location" => %{"lat" => -30.5, "lon" => -20.25}
          })
        end)

      assert {:error, ["#/trip/contacts: this server does not store it yet"]} =
               Trips.import_trip(scope, with_contacts)

      assert {:error, ["#/trip/days/1/lodging: this server does not store it yet"]} =
               Trips.import_trip(scope, with_lodging)

      empty = export_of(trip, &Map.merge(&1, %{"contacts" => [], "alert_params" => %{}}))
      assert {:ok, _} = Trips.import_trip(scope, empty)
    end

    test "refuses days that are not numbered 1, 2, 3... in order", %{scope: scope} do
      export =
        export_of(built_trip(scope), &Map.update!(&1, "days", fn days -> Enum.reverse(days) end))

      assert {:error, [_, _]} = Trips.import_trip(scope, export)
    end

    test "refuses what is not a JSON object", %{scope: scope} do
      assert {:error, ["#: must be a JSON object"]} = Trips.import_trip(scope, [])
    end
  end

  describe "road or parked (AL-04)" do
    test "follows the days with legs of the trip in progress", %{scope: scope} do
      trip =
        trip_fixture(scope, %{departure_date: ~D[2026-03-10], time_zone: "America/Sao_Paulo"})

      {:ok, road_day} = Trips.add_day(scope, trip)
      {:ok, _rest_day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_leg(scope, road_day, %{name: "Trecho"})

      # Day 1 in the trip's time zone, before and after the trip starts.
      assert Trips.mode_at(~U[2026-03-10 15:00:00Z]) == :parked
      {:ok, trip} = Trips.start_trip(scope, trip)
      assert Trips.mode_at(~U[2026-03-10 15:00:00Z]) == :road
      # 23:00 local on day 1 is already the 11th in UTC.
      assert Trips.mode_at(~U[2026-03-11 02:00:00Z]) == :road
      # Day 2 has no legs: a rest day. Day 3 is not planned.
      assert Trips.mode_at(~U[2026-03-11 15:00:00Z]) == :parked
      assert Trips.mode_at(~U[2026-03-12 15:00:00Z]) == :parked

      {:ok, _} = Trips.finish_trip(scope, trip)
      assert Trips.mode_at(~U[2026-03-10 15:00:00Z]) == :parked
    end
  end
end
