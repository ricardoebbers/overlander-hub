defmodule Overlander.Trips.OvernightPlacesTest do
  # The trip's overnight places, the road between them and applying a split
  # into days (#119). Not async: the fake OSRM changes shared config. Made-up
  # places on a grid in open ocean; the fake drives a degree of longitude in
  # two hours.
  use Overlander.DataCase, async: false
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.FakeOsrm
  alias Overlander.Trips
  alias Overlander.Trips.{Day, Daylight, Leg, OvernightPlace, RouteLeg, Trip}

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-03-20]})
    %{scope: scope, owner: owner, trip: trip}
  end

  # Two hours and 100 km per degree of longitude between the points asked.
  defp fake_roads do
    FakeOsrm.start!(fn coordinates ->
      points =
        for pair <- String.split(coordinates, ";"),
            do: pair |> String.split(",") |> Enum.map(&String.to_float/1)

      degrees =
        points
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(fn [[lon1, _], [lon2, _]] -> abs(lon2 - lon1) end)
        |> Enum.sum()

      body = %{
        "code" => "Ok",
        "routes" => [
          %{
            "geometry" => %{"type" => "LineString", "coordinates" => points},
            "distance" => degrees * 100_000,
            "duration" => degrees * 7200
          }
        ]
      }

      {200, Jason.encode!(body)}
    end)
  end

  defp add_places(scope, trip, lons, opts \\ []) do
    must = Keyword.get(opts, :must, [])

    for {lon, i} <- Enum.with_index(lons) do
      {:ok, place} =
        Trips.add_overnight_place(scope, trip, %{
          name: "Lugar #{i}",
          coordinates: "-30.0, #{lon}",
          must_stop: i in must
        })

      place
    end
  end

  defp reader_scope(owner) do
    {reader, _} = reader_fixture(owner)
    Scope.for_user(reader)
  end

  defp route_places(trip), do: perform_job(RouteLeg, %{trip_id: trip.id})
  defp reload(scope, trip), do: Trips.get_trip(scope, trip.id)

  defp split(scope, trip) do
    {:ok, days} = scope |> reload(trip) |> Trips.day_split()
    days
  end

  defp limits(scope, trip, attrs) do
    {:ok, _} = Trips.update_split_limits(scope, trip, attrs)
  end

  describe "places" do
    test "only the owner adds them; each change asks for the roads between them",
         %{scope: scope, owner: owner, trip: trip} do
      assert {:error, :forbidden} =
               Trips.add_overnight_place(
                 reader_scope(owner),
                 trip,
                 %{name: "Lugar", coordinates: "-30, -20"}
               )

      [a, b, c] = add_places(scope, trip, [-20.0, -21.0, -22.0])
      assert [_] = all_enqueued(worker: RouteLeg, args: %{trip_id: trip.id})
      assert Enum.map(reload(scope, trip).overnight_places, & &1.position) == [1, 2, 3]

      for change <- [
            fn -> Trips.update_item(scope, b, %{coordinates: "-30.0, -21.5"}) end,
            fn -> Trips.move_item(scope, c, 1) end,
            fn -> Trips.delete_item(scope, a) end
          ] do
        Repo.delete_all(Oban.Job)
        change.()
        assert_enqueued(worker: RouteLeg, args: %{trip_id: trip.id})
      end

      assert Enum.map(reload(scope, trip).overnight_places, &{&1.name, &1.position}) ==
               [{"Lugar 2", 1}, {"Lugar 1", 2}]

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Trips.add_overnight_place(scope, trip, %{name: "", coordinates: "no mar"})

      assert Keyword.has_key?(errors, :name)
      assert Keyword.has_key?(errors, :coordinates)
    end

    test "the road between each two is asked once, reused from a leg, and again when a place moves",
         %{scope: scope, trip: trip} do
      fake_roads()
      # A leg already through the first two points: its road is reused.
      {:ok, day} = Trips.add_day(scope, trip)

      {:ok, _leg} =
        Trips.add_leg_with_stops(scope, day, %{name: "Trecho"}, [
          stop_attrs(%{coordinates: "-30.0, -20.0"}),
          stop_attrs(%{coordinates: "-30.0, -21.0"})
        ])

      [leg] = reload(scope, trip).days |> hd() |> Map.fetch!(:legs)
      assert :ok = perform_job(RouteLeg, %{leg_id: leg.id})
      assert_received {:osrm_request, "-20.0,-30.0;-21.0,-30.0", _, _, _}

      RouteLeg.subscribe(trip.id)
      [_a, _b, c] = add_places(scope, trip, [-20.0, -21.0, -22.0])
      assert :ok = route_places(trip)
      assert_received {:osrm_request, "-21.0,-30.0;-22.0,-30.0", _, _, _}
      refute_received {:osrm_request, _, _, _, _}
      assert_received {:routed, {:place, id}} when id == c.id

      [a, b, c] = reload(scope, trip).overnight_places
      assert OvernightPlace.drive(a, b) == {100_000, 7200}
      assert OvernightPlace.drive(b, c) == {100_000, 7200}

      # Known: not asked again.
      assert :ok = route_places(trip)
      refute_received {:osrm_request, _, _, _, _}

      # Moving the middle place changes both its stretches.
      {:ok, _} = Trips.update_item(scope, b, %{coordinates: "-30.0, -20.5"})
      [a, b, _c] = reload(scope, trip).overnight_places
      assert OvernightPlace.drive(a, b) == :unknown
      assert :ok = route_places(trip)
      assert_received {:osrm_request, "-20.0,-30.0;-20.5,-30.0", _, _, _}
      assert_received {:osrm_request, "-20.5,-30.0;-22.0,-30.0", _, _, _}
      [a, b, c] = reload(scope, trip).overnight_places
      assert OvernightPlace.drive(a, b) == {50_000, 3600}
      assert OvernightPlace.drive(b, c) == {150_000, 10_800}
    end

    test "an outage keeps what was found and is retried", %{scope: scope, trip: trip} do
      FakeOsrm.start!(fn _ -> {503, "busy"} end)
      [a, b] = add_places(scope, trip, [-20.0, -21.0])
      assert {:error, :unavailable} = route_places(trip)
      assert OvernightPlace.drive(a, b) == :unknown

      FakeOsrm.start!(fn _ -> {400, ~s({"code":"NoRoute"})} end)
      assert :ok = route_places(trip)
      [a, b] = reload(scope, trip).overnight_places
      assert OvernightPlace.drive(a, b) == :no_road
    end
  end

  describe "day_split/1" do
    test "waits for a departure date and every stretch's road", %{scope: scope, trip: trip} do
      fake_roads()
      assert {:error, :too_few} = scope |> reload(trip) |> Trips.day_split()
      {:ok, undated} = Trips.update_trip(scope, trip, %{departure_date: nil})
      [a, b, c] = add_places(scope, undated, [-20.0, -21.0, -22.0])
      assert {:error, :no_date} = scope |> reload(trip) |> Trips.day_split()

      {:ok, _} = Trips.update_trip(scope, undated, %{departure_date: "2030-03-20"})

      assert {:error, {:missing, missing}} = scope |> reload(trip) |> Trips.day_split()

      assert Enum.map(missing, fn {from, to, why} -> {from.id, to.id, why} end) ==
               [{a.id, b.id, :unknown}, {b.id, c.id, :unknown}]

      assert :ok = route_places(trip)
      assert [day] = split(scope, trip)
      assert {day.from.id, day.to.id, Enum.map(day.through, & &1.id)} == {a.id, c.id, [b.id]}
    end

    test "fills the trip's days in order, skipping the rest days of a stay of several nights",
         %{scope: scope, trip: trip} do
      fake_roads()
      add_places(scope, trip, [-20.0, -21.0, -22.0, -23.0])
      assert :ok = route_places(trip)
      limits(scope, trip, %{max_drive_minutes: 120})

      {:ok, first} = Trips.add_day(scope, trip)
      {:ok, _rest} = Trips.add_day(scope, trip)
      {:ok, third} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_lodging(scope, first, lodging_attrs(%{nights: 2}))
      {:ok, _} = Trips.add_leg(scope, third, %{name: "Feito à mão"})

      assert [one, two, three] = split(scope, trip)
      assert {one.position, one.action, one.date} == {1, :fill, ~D[2030-03-20]}
      assert {two.position, two.action, two.date} == {3, :shaped, ~D[2030-03-22]}
      assert {three.position, three.action} == {4, :new}
      assert one.drive_start == ~T[08:00:00]
      # Two hours of road and an hour's break.
      assert one.drive_end == ~T[11:00:00]

      assert one.legs == [
               %{
                 name: "Lugar 0 → Lugar 1",
                 stops: [
                   %{name: "Lugar 0", kind: "start", lat: -30.0, lon: -20.0},
                   %{name: "Lugar 1", kind: "end", lat: -30.0, lon: -21.0}
                 ]
               }
             ]
    end

    test "a stay that runs past the last day keeps its rest days empty, applied too",
         %{scope: scope, trip: trip} do
      fake_roads()
      add_places(scope, trip, [-20.0, -21.0, -22.0, -23.0])
      assert :ok = route_places(trip)
      limits(scope, trip, %{max_drive_minutes: 120})
      {:ok, first} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_lodging(scope, first, lodging_attrs(%{nights: 3}))

      days = split(scope, trip)
      assert Enum.map(days, &{&1.position, &1.action}) == [{1, :fill}, {4, :new}, {5, :new}]
      assert {:ok, 3} = Trips.apply_day_split(scope, trip, days, false, false)

      # One history line for the whole split (ADR 0021).
      assert [%{item_type: "day_split", action: "applied", diff: %{"days" => 3}} | _] =
               Trips.list_changes(scope, trip)

      assert Enum.map(reload(scope, trip).days, &{&1.position, length(&1.legs)}) ==
               [{1, 1}, {2, 0}, {3, 0}, {4, 1}, {5, 1}]
    end

    test "a stay within 15 km counts as one nearby", %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)

      {:ok, _} =
        Trips.add_stay_candidate(scope, day, %{name: "Pousada", coordinates: "-30.1, -20.0"})

      trip = reload(scope, trip)

      # 0.1° of latitude is about 11 km; 0.2° about 22 km.
      assert Trips.stay_nearby?(trip, %{lat: -30.0, lon: -20.0})
      refute Trips.stay_nearby?(trip, %{lat: -29.9, lon: -20.0})
    end
  end

  describe "apply_day_split/5" do
    setup %{scope: scope, trip: trip} do
      fake_roads()
      add_places(scope, trip, [-20.0, -21.0, -22.0, -23.0])
      assert :ok = route_places(trip)
      for _ <- 1..3, do: assert_received({:osrm_request, _, _, _, _})
      limits(scope, trip, %{max_drive_minutes: 240, start: "sunrise"})
      :ok
    end

    test "adds the days with a leg per stretch, stops and driving hours from the sun, reusing the roads",
         %{scope: scope, trip: trip} do
      days = split(scope, trip)
      Repo.delete_all(Oban.Job)
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, days, false, false)

      [one, two] = reload(scope, trip).days
      assert Enum.map(one.legs, & &1.name) == ["Lugar 0 → Lugar 1", "Lugar 1 → Lugar 2"]
      assert Enum.map(two.legs, & &1.name) == ["Lugar 2 → Lugar 3"]
      assert Enum.map(hd(one.legs).stops, & &1.kind) == ["start", "rest"]
      assert Enum.map(List.last(one.legs).stops, & &1.kind) == ["rest", "end"]

      # Driving starts at sunrise at the day's first place, on its date.
      %{sun: {sunrise, _}} = Daylight.sun(~D[2030-03-21], -30.0, -22.0)
      assert two.drive_start == sunrise |> DateTime.to_time() |> Time.truncate(:second)

      # Each new leg's road is already known from the places: nothing is asked.
      for leg <- one.legs ++ two.legs do
        assert_enqueued(worker: RouteLeg, args: %{leg_id: leg.id})
        assert :ok = perform_job(RouteLeg, %{leg_id: leg.id})
      end

      refute_received {:osrm_request, _, _, _, _}

      assert Enum.all?(
               reload(scope, trip).days |> Enum.flat_map(& &1.legs),
               &(Leg.drive(&1) == {100_000, 7200})
             )

      # Applied as proposed, the days are the same: nothing more to write.
      assert Enum.map(split(scope, trip), & &1.action) == [:same, :same]
      assert {:ok, 0} = Trips.apply_day_split(scope, trip, split(scope, trip), false, false)
    end

    test "keeps the days the owner shaped unless they choose to replace them",
         %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip, %{title: "Dia teste"})
      {:ok, _} = Trips.update_item(scope, day, %{drive_start: "07:00"})
      {:ok, _} = Trips.add_lodging(scope, day, lodging_attrs())

      days = split(scope, trip)
      assert Enum.map(days, & &1.action) == [:shaped, :new]
      assert {:ok, 1} = Trips.apply_day_split(scope, trip, days, false, false)
      [kept, added] = reload(scope, trip).days
      assert {kept.drive_start, kept.legs} == {~T[07:00:00], []}
      assert [_] = added.legs

      days = split(scope, trip)
      assert Enum.map(days, & &1.action) == [:shaped, :same]
      assert {:ok, 1} = Trips.apply_day_split(scope, trip, days, true, false)
      [replaced, _] = reload(scope, trip).days
      assert length(replaced.legs) == 2
      # What a split never writes stays.
      assert {replaced.title, replaced.lodging.name} == {"Dia teste", "Pousada Teste"}
    end

    test "the legs a split replaced, with their stops, can be put back from the history beside its own (#188)",
         %{scope: scope, owner: owner, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, first} = Trips.add_leg(scope, day, %{name: "Feito à mão", notes: "Nota teste"})
      {:ok, stop} = Trips.add_stop(scope, first, stop_attrs(%{name: "Parada Teste"}))
      {:ok, second} = Trips.add_leg(scope, day, %{name: "Outro à mão"})

      days = split(scope, trip)
      assert Enum.map(days, & &1.action) == [:shaped, :new]
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, days, true, false)

      # The split's own line, and one for each leg it replaced, holding what it held.
      assert [
               %{action: "applied", item_type: "day_split"},
               %{action: "replaced", item_type: "leg", day: 1} = second_line,
               %{action: "replaced", item_type: "leg", day: 1} = first_line
               | _
             ] = Trips.list_changes(scope, trip)

      assert {first_line.item_id, first_line.label} == {first.id, "Feito à mão"}
      assert second_line.item_id == second.id

      assert {:error, :forbidden} = Trips.undo_change(reader_scope(owner), first_line)

      # Each back at its old number among the day's legs (as a removed leg is);
      # the split's legs stay.
      assert {:ok, _} = Trips.undo_change(scope, first_line)
      assert {:ok, _} = Trips.undo_change(scope, second_line)
      [back, _] = reload(scope, trip).days

      assert Enum.map(back.legs, &{&1.id, &1.name}) == [
               {first.id, "Feito à mão"},
               {second.id, "Outro à mão"},
               {Enum.at(back.legs, 2).id, "Lugar 0 → Lugar 1"},
               {Enum.at(back.legs, 3).id, "Lugar 1 → Lugar 2"}
             ]

      assert hd(back.legs).notes == "Nota teste"
      assert [%{id: stop_id, name: "Parada Teste"}] = hd(back.legs).stops
      assert stop_id == stop.id

      assert [%{action: "restored", item_type: "leg"} | _] = Trips.list_changes(scope, trip)
      assert {:error, :already_undone} = Trips.undo_change(scope, first_line)
    end

    test "a replaced leg whose day is gone says so and stays in the history (#188)",
         %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Feito à mão"})
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, split(scope, trip), true, false)
      [_applied, replaced | _] = Trips.list_changes(scope, trip)
      {:ok, _} = Trips.delete_item(scope, Trips.get_item(reload(scope, trip), :day, day.id))

      assert {:error, :parent_gone} = Trips.undo_change(scope, replaced)
      assert Repo.reload!(replaced).undone_at == nil
    end

    test "days filled, added or with hours refreshed replace no legs and write no such line",
         %{scope: scope, trip: trip} do
      {:ok, _} = Trips.add_day(scope, trip)
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, split(scope, trip), false, false)
      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: "2030-05-20"})
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, split(scope, trip), false, true)

      refute Enum.any?(Trips.list_changes(scope, trip), &(&1.action == "replaced"))
    end

    test "after the departure moves, offers to refresh the hours of the days on the sun, keeping their legs (#184)",
         %{scope: scope, trip: trip} do
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, split(scope, trip), false, false)
      [one, two] = reload(scope, trip).days
      {:ok, _} = Trips.update_item(scope, hd(one.legs), %{notes: "Nota teste"})
      # Day 2's start moved by hand: not told from a moved date, so offered too.
      {:ok, _} = Trips.update_item(scope, two, %{drive_start: "05:00"})

      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: "2030-05-20"})
      days = split(scope, trip)
      assert Enum.map(days, & &1.action) == [:sun, :sun]

      # Kept unless the owner chooses to refresh them.
      assert {:ok, 0} = Trips.apply_day_split(scope, trip, days, true, false)

      assert Enum.map(reload(scope, trip).days, & &1.drive_start) == [
               one.drive_start,
               ~T[05:00:00]
             ]

      # Refreshed: the hours follow the sun of the new date and last as long;
      # the legs, and their notes, stay as they were.
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, days, false, true)
      [moved, _] = reload(scope, trip).days
      %{sun: {sunrise, _}} = Daylight.sun(~D[2030-05-20], -30.0, -20.0)
      assert moved.drive_start == sunrise |> DateTime.to_time() |> Time.truncate(:second)
      assert moved.drive_start != one.drive_start

      assert Time.diff(moved.drive_end, moved.drive_start) ==
               Time.diff(one.drive_end, one.drive_start)

      assert Enum.map(moved.legs, & &1.id) == Enum.map(one.legs, & &1.id)
      assert hd(moved.legs).notes == "Nota teste"
      assert Enum.map(split(scope, trip), & &1.action) == [:same, :same]
    end

    test "the split's legs with another end, or under a fixed start time, are shaped by hand",
         %{scope: scope, trip: trip} do
      assert {:ok, 2} = Trips.apply_day_split(scope, trip, split(scope, trip), false, false)
      # A longer break moves only the end: not the sun.
      limits(scope, trip, %{max_drive_minutes: 240, start: "sunrise", break_minutes: 90})
      assert Enum.map(split(scope, trip), & &1.action) == [:shaped, :shaped]

      limits(scope, trip, %{max_drive_minutes: 240, start: "time", start_time: "06:00"})
      assert Enum.map(split(scope, trip), & &1.action) == [:shaped, :shaped]
    end

    test "refuses, writing nothing, when the split changed since the owner saw it",
         %{scope: scope, owner: owner, trip: trip} do
      days = split(scope, trip)
      limits(scope, trip, %{max_drive_minutes: 480})
      assert {:error, :changed} = Trips.apply_day_split(scope, trip, days, false, false)
      assert reload(scope, trip).days == []

      assert {:error, :forbidden} =
               Trips.apply_day_split(reader_scope(owner), trip, days, false, false)

      assert Repo.aggregate(Day, :count) == 0
    end
  end

  test "limits are the owner's, checked, with defaults until saved", %{
    scope: scope,
    owner: owner,
    trip: trip
  } do
    assert %{max_drive_minutes: 480, start: "time"} = Trip.split_limits(trip)

    assert {:error, %Ecto.Changeset{errors: errors}} =
             Trips.update_split_limits(scope, trip, %{max_drive_minutes: 0, start: "noon"})

    assert Keyword.has_key?(errors, :max_drive_minutes)
    assert Keyword.has_key?(errors, :start)

    assert {:error, :forbidden} =
             Trips.update_split_limits(reader_scope(owner), trip, %{})

    assert {:ok, saved} = Trips.update_split_limits(scope, trip, %{daylight_minutes: 90})
    assert %{daylight_minutes: 90, max_drive_minutes: 480} = reload(scope, saved).split_limits
  end
end
