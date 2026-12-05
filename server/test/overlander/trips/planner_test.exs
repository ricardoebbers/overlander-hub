defmodule Overlander.Trips.PlannerTest do
  # Planning a trip from an origin and a destination (#203). The road and its
  # towns are made up, in open ocean (`Overlander.PlanFixtures`).
  use Overlander.DataCase, async: true
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.AccountsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.{FakeOsrm, FakeOverpass, PlanFixtures}
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, Planner, PlanRequest, RouteLeg}

  # Six hours and ten minutes of driving at most, from 08:00 UTC.
  defp request(attrs \\ %{}) do
    params =
      Map.merge(
        %{
          "name" => "Viagem planejada",
          "departure_date" => "2030-03-20",
          "time_zone" => "Etc/UTC",
          "min_lodgings" => "3",
          "limits" => %{
            "max_drive_minutes" => "370",
            "break_minutes" => "60",
            "daylight_minutes" => "60",
            "start" => "time",
            "start_time" => "08:00"
          }
        },
        attrs
      )

    {:ok, request} =
      PlanRequest.new() |> PlanRequest.changeset(params) |> Ecto.Changeset.apply_action(:insert)

    request
  end

  defp points, do: [PlanFixtures.origin(), PlanFixtures.destination()]

  defp found do
    PlanFixtures.start_services!()
    {:ok, found} = Planner.find(points())
    found
  end

  defp propose(found, request, forced \\ [], dropped \\ []) do
    Planner.propose(
      found,
      request,
      PlanFixtures.origin(),
      PlanFixtures.destination(),
      MapSet.new(forced),
      MapSet.new(dropped)
    )
  end

  defp names({:ok, days}), do: for(day <- days, do: {day.from.name, day.to.name})

  # The messages this test process received so far, oldest first.
  defp messages do
    receive do
      message -> [message | messages()]
    after
      0 -> []
    end
  end

  describe "road quality" do
    test "a step is on a good road by its class or its national road number" do
      good = [
        %{ref: nil, classes: ["motorway"]},
        %{ref: nil, classes: ["toll", "restricted"]},
        %{ref: "BR-000", classes: []},
        %{ref: "SP-000;BR-000", classes: []},
        %{ref: "N1", classes: []},
        %{ref: "N-000", classes: []}
      ]

      bad = [
        %{ref: nil, classes: []},
        %{ref: "SP-000", classes: ["ferry"]},
        %{ref: "XX-1", classes: []},
        %{ref: "BRX", classes: []},
        %{ref: "RN-000", classes: []}
      ]

      assert Enum.all?(good, &Planner.good?/1)
      refute Enum.any?(bad, &Planner.good?/1)
    end

    test "the best roads within 20% of the fastest win; past that, the fastest" do
      weighed = fn road ->
        Planner.weigh(%{
          line: road.points,
          metres: road.metres,
          seconds: road.seconds,
          steps: Enum.map(road.steps, &Map.merge(%{ref: nil, classes: []}, &1))
        })
      end

      fastest = weighed.(PlanFixtures.fastest_road())
      better = weighed.(PlanFixtures.better_road())

      assert_in_delta better.share, 4 / 6, 0.0001
      assert fastest.share == 0.0
      assert Planner.choose([fastest, better]) == {better, fastest}

      # 20% slower is allowed; a second more is not.
      slow = %{better | seconds: fastest.seconds * 1.2}
      assert Planner.choose([fastest, slow]) == {slow, fastest}
      too_slow = %{better | seconds: fastest.seconds * 1.2 + 1}
      assert Planner.choose([fastest, too_slow]) == {fastest, fastest}

      # Equally good: the faster.
      assert Planner.choose([better, %{better | seconds: better.seconds + 60}]) ==
               {better, better}
    end
  end

  describe "find/2" do
    test "takes the better road, the towns along it in order, and their lodgings" do
      PlanFixtures.start_services!()
      test = self()
      assert {:ok, found} = Planner.find(points(), &send(test, {:progress, &1}))

      assert found.offered == 2
      assert found.route.seconds == 43_200.0
      assert found.fastest.seconds == 39_600.0
      assert_in_delta found.route.share, 4 / 6, 0.0001

      assert for(t <- found.towns, do: {t.name, t.lodgings}) == [
               {"Vila Teste A", 5},
               {"Vila Teste B", 1},
               {"Vila Teste C", 4},
               {"Vila Teste D", 6},
               {"Vila Teste E", 2}
             ]

      # Each at its place along the road: a degree is 100 km and 2 h.
      [a | _] = found.towns
      assert_in_delta a.metres, 100_000, 1
      assert_in_delta a.seconds, 7_200, 1
      assert_in_delta a.good, 100_000, 1
      assert a.offset in 1_000..1_200
      # And the drive from there into it and back, as OSRM finds it (#210).
      assert {a.way_in, a.way_out} == {{2_000, 180}, {2_000, 180}}

      # On dual carriageways from C on, in OpenStreetMap (#208): half the
      # 50 km before C, and the 300 km after it.
      assert_in_delta a.dual, 0, 1
      assert_in_delta Enum.at(found.towns, 2).dual, 25_000, 1
      assert {600_000.0, dual} = elem(found.dual, tuple_size(found.dual) - 1)
      assert_in_delta dual, 325_000, 1

      assert_received {:progress, :route}
      assert_received {:progress, {:towns, 1, 1}}
      assert_received {:progress, {:dual, 1, 1}}
      assert_received {:progress, {:drives, 1, 1}}
      assert_received {:progress, {:lodgings, 1, 1}}
      assert_received {:osrm_request, _, %{"alternatives" => "3", "steps" => "true"}, _, _}
      # One table for the five towns: the road's point nearest each, then the town.
      assert_received {:osrm_request, table, %{"annotations" => "distance,duration"} = query, _,
                       _}

      assert String.starts_with?(table, "-21.0,-30.0;-21.0,-30.01;-22.0,-30.0;")
      assert length(String.split(table, ";")) == 10
      # Each road point on a road heading west, as the road does.
      assert query["bearings"] == String.duplicate("270,90;;", 4) <> "270,90;"
      # One query for the towns near the road, one for their lodgings.
      assert_received {:overpass_request, towns_query, _, _}
      # 5 km of the road, plus the most the road strays from the line asked.
      assert towns_query =~ "around:7500,-30.0,-20.0,"
      # One query for the dual carriageways at the same points, each looked at
      # within 10 m for a motorway, or a trunk road mapped one-way (#208).
      assert_received {:overpass_request, dual_query, _, _}
      assert FakeOverpass.points(dual_query) == PlanFixtures.line()
      assert dual_query =~ ~s|way(around:10,-30.0,-20.0)["highway"="motorway"]["oneway"!="no"];|
      assert dual_query =~ ~s|way(around:10,-30.0,-20.0)["highway"="trunk"]["oneway"~"^(yes|
      assert_received {:overpass_request, lodgings_query, _, _}
      assert length(FakeOverpass.arounds(lodgings_query)) == 5
      refute_received {:overpass_request, _, _, _}
    end

    test "asks about the dual carriageways of a long road in a few queries, once (#208)" do
      # About 3,000 km east along latitude -30, all in open ocean, a point
      # every 1 km.
      line = for i <- 0..3_000, do: [-30.0, -45.0 + i * 0.0104]

      road = %{
        points: line,
        metres: 3_000_000,
        seconds: 108_000,
        steps: [%{metres: 3_000_000, seconds: 108_000, ref: nil}]
      }

      FakeOsrm.start!(fn _ -> FakeOsrm.routes([road]) end)
      FakeOverpass.start!(&PlanFixtures.overpass/1)

      far = [
        %{name: "Porto Teste", lat: -30.0, lon: -45.0},
        %{name: "Cais Teste", lat: -30.0, lon: -13.8}
      ]

      assert {:ok, found} = Planner.find(far)
      dual = for {:overpass_request, query, _, _} <- messages(), query =~ "highway", do: query
      # A point every 5 km: some 600, at most 150 a query.
      assert length(dual) == 5
      assert Enum.all?(dual, &(length(FakeOverpass.points(&1)) <= 150))
      # Dual up to longitude -23: 22 of its 31.2 degrees.
      {metres, on_dual} = elem(found.dual, tuple_size(found.dual) - 1)
      assert_in_delta on_dual / metres, 22 / 31.2, 0.01

      # Planned again: Overpass answers from its cache.
      assert {:ok, _} = Planner.find(far)
      refute Enum.any?(messages(), &match?({:overpass_request, _, _, _}, &1))
    end

    test "keeps only the towns within 5 km of the road, and counts only their lodgings" do
      FakeOsrm.start!(fn _ ->
        FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()])
      end)

      # About 6.7 km off the road: Overpass returns it, the planner drops it.
      far = {106, "Vila Teste Longe", -30.06, -21.5}

      FakeOverpass.start!(fn query ->
        cond do
          query =~ "tourism" ->
            query |> FakeOverpass.arounds() |> Enum.map(fn _ -> 9 end) |> FakeOverpass.counts()

          query =~ "place" ->
            FakeOverpass.towns(PlanFixtures.towns() ++ [far])

          true ->
            PlanFixtures.overpass(query)
        end
      end)

      assert {:ok, found} = Planner.find(points())
      refute Enum.any?(found.towns, &(&1.id == 106))
      assert length(found.towns) == 5

      assert_received {:overpass_request, _towns_query, _, _}
      assert_received {:overpass_request, _dual_query, _, _}
      assert_received {:overpass_request, lodgings_query, _, _}
      refute [[-30.06, -21.5]] in FakeOverpass.arounds(lodgings_query)
    end

    test "leaves out a town OSRM finds no road into from the road, and counts only the others" do
      FakeOsrm.start!(
        fn _ -> FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()]) end,
        fn coordinates ->
          # B is on an island: no road there, and none back.
          FakeOsrm.table(coordinates, fn from, to ->
            if [-30.01, -22.0] in [from, to], do: nil, else: {2_000, 180}
          end)
        end
      )

      FakeOverpass.start!(&PlanFixtures.overpass/1)

      assert {:ok, found} = Planner.find(points())
      assert Enum.map(found.towns, & &1.id) == [101, 103, 104, 105]
      assert_received {:overpass_request, _towns_query, _, _}
      assert_received {:overpass_request, _dual_query, _, _}
      assert_received {:overpass_request, lodgings_query, _, _}
      refute [[-30.01, -22.0]] in FakeOverpass.arounds(lodgings_query)
    end

    test "a town OSRM refuses to place on a road does not stop the plan: asked alone, left out" do
      FakeOsrm.start!(
        fn _ -> FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()]) end,
        fn coordinates ->
          if coordinates =~ "-22.0,-30.01",
            do: {400, ~s({"code":"NoSegment"})},
            else: FakeOsrm.table(coordinates, fn _, _ -> {2_000, 180} end)
        end
      )

      FakeOverpass.start!(&PlanFixtures.overpass/1)

      assert {:ok, found} = Planner.find(points())
      assert Enum.map(found.towns, & &1.id) == [101, 103, 104, 105]
      assert Enum.all?(found.towns, &(&1.way_in == {2_000, 180}))

      # The five together, then each alone.
      tables =
        for {:osrm_request, coordinates, %{"annotations" => _}, _, _} <- messages(),
            do: coordinates

      assert length(tables) == 6
      assert "-21.0,-30.0;-21.0,-30.01" in tables
    end

    test "names the service that did not answer" do
      FakeOsrm.start!(fn _ -> {503, "busy"} end)
      assert Planner.find(points()) == {:error, {:osrm, :unavailable}}

      FakeOsrm.start!(fn _ -> {400, ~s({"code":"NoRoute"})} end)
      assert Planner.find(points()) == {:error, {:osrm, :no_route}}

      FakeOsrm.start!(fn _ ->
        FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()])
      end)

      FakeOverpass.start!(fn _ -> {504, "timeout"} end)
      assert Planner.find(points()) == {:error, {:overpass, :unavailable}}

      # The towns came, the drives into them did not: not "no road through
      # these points" (#210).
      FakeOverpass.start!(&PlanFixtures.overpass/1)

      FakeOsrm.start!(
        fn _ -> FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()]) end,
        fn _ -> {503, "busy"} end
      )

      assert Planner.find(points()) == {:error, {:osrm, :unavailable}}

      # The towns and the drives came, the lodgings did not.
      FakeOsrm.start!(fn _ ->
        FakeOsrm.routes([PlanFixtures.fastest_road(), PlanFixtures.better_road()])
      end)

      FakeOverpass.start!(fn query ->
        if query =~ "tourism", do: {429, "busy"}, else: PlanFixtures.overpass(query)
      end)

      assert Planner.find(points()) == {:error, {:overpass, :unavailable}}

      # The towns came, the dual carriageways did not (#208).
      FakeOverpass.start!(fn query ->
        if query =~ "highway", do: {504, "timeout"}, else: PlanFixtures.overpass(query)
      end)

      assert Planner.find(points()) == {:error, {:overpass, :dual}}
    end
  end

  describe "propose/6" do
    test "nights in towns with enough lodgings, split by the existing day split" do
      plan = propose(found(), request())

      assert Enum.map(plan.candidates, & &1.name) == [
               "Vila Teste A",
               "Vila Teste C",
               "Vila Teste D"
             ]

      # Six hours to C, six more to the end: two days.
      assert names(plan.split) == [
               {"Porto Teste", "Vila Teste C"},
               {"Vila Teste C", "Cais Teste"}
             ]

      assert plan.nights == MapSet.new([103])

      # Each day drives the road and, at C, 2 km and 3 minutes off it into
      # the town or back onto it (#210); the first passes A without driving
      # into it.
      {:ok, [one, two]} = plan.split
      assert {one.metres, one.seconds, one.action} == {302_000, 21_780, :new}
      assert {two.metres, two.seconds} == {302_000, 21_780}
      assert {one.drive_start, one.drive_end} == {~T[08:00:00], ~T[15:03:00]}

      # The first 300 km are on BR-000; then 100 km of motorway out of 300.
      assert_in_delta plan.good[1], 1.0, 0.0001
      assert_in_delta plan.good[2], 1 / 3, 0.0001
      # In OpenStreetMap, dual carriageways from C on (#208): the first day
      # reaches them only on its last 50 km, counted by halves.
      assert_in_delta plan.dual[1], 25 / 300, 0.0001
      assert_in_delta plan.dual[2], 1.0, 0.0001

      # The trip to save: the origin, the night and the destination, each
      # with its stretch of the road.
      assert Enum.map(plan.trip.overnight_places, & &1.name) ==
               ["Porto Teste", "Vila Teste C", "Cais Teste"]

      [_, c, end_] = plan.trip.overnight_places
      assert {c.route_metres, c.route_seconds} == {302_000, 21_780}
      assert {end_.route_metres, end_.route_seconds} == {302_000, 21_780}
      assert hd(c.route) == [-30.0, -20.0]
      assert List.last(c.route) == [-30.01, -23.0]
    end

    test "the drive off the road into a night's town counts towards the day's limit (#210)" do
      # Six hours of road fit in 362 minutes; with the 3 minutes into C, not.
      limits = %{
        "max_drive_minutes" => "362",
        "break_minutes" => "60",
        "daylight_minutes" => "60",
        "start" => "time",
        "start_time" => "08:00"
      }

      plan = propose(found(), request(%{"limits" => limits}))

      assert {:ok, days} = plan.split
      refute {"Porto Teste", "Vila Teste C"} in names(plan.split)
      assert Enum.all?(days, &(&1.seconds <= 362 * 60))
    end

    test "a town forced in is a night; one dropped is never one; a higher bar leaves none" do
      found = found()

      forced = propose(found, request(), [102])

      assert [{"Porto Teste", "Vila Teste B"}, {"Vila Teste B", _}, {_, "Cais Teste"}] =
               names(forced.split)

      assert 102 in forced.nights
      assert Enum.find(forced.trip.overnight_places, &(&1.name == "Vila Teste B")).must_stop

      dropped = propose(found, request(), [], [103])

      assert names(dropped.split) == [
               {"Porto Teste", "Vila Teste A"},
               {"Vila Teste A", "Vila Teste D"},
               {"Vila Teste D", "Cais Teste"}
             ]

      # No town has 7 lodgings: twelve hours in one day do not fit, and the
      # split says which stretch.
      none = propose(found, request(%{"min_lodgings" => "7"}))
      assert none.candidates == []

      assert {:error, {:no_fit, %{name: "Porto Teste"}, %{name: "Cais Teste"}, 1, reasons}} =
               none.split

      assert {:drive, 43_200} in reasons
    end
  end

  describe "villages (#209)" do
    # The queries the fake Overpass received so far, oldest first.
    defp queries do
      receive do
        {:overpass_request, query, _, _} -> [query | queries()]
      after
        0 -> []
      end
    end

    defp lons(query), do: for(around <- FakeOverpass.arounds(query), [_, lon] <- around, do: lon)

    test "a stretch with no candidate within a day gets the villages along it only, asked once" do
      found = found()
      _ = queries()

      # Only D has 6 lodgings, 8 hours from the origin: no split fits, and
      # villages are wanted between the origin and D.
      plan = propose(found, request(%{"min_lodgings" => "6"}))

      assert {:error, {:no_fit, %{name: "Porto Teste"}, %{name: "Vila Teste D"}, 1, _}} =
               plan.split

      assert plan.village_stretches == [{0, 8}]

      test = self()

      assert {:ok, with_villages} =
               Planner.find_villages(found, plan.village_stretches, &send(test, {:progress, &1}))

      # The village along the stretch joins the towns in road order with its
      # lodgings; the one past D does not, although Overpass returned it.
      assert [%{id: 201, name: "Aldeia Teste", place: "village", lodgings: 8} = village] =
               Enum.filter(with_villages.towns, &(&1.place == "village"))

      assert_in_delta village.metres, 300_000, 1
      assert {village.way_in, village.way_out} == {{2_000, 180}, {2_000, 180}}
      assert_received {:osrm_request, "-23.0,-30.0;-23.0,-30.02", %{"annotations" => _}, _, _}
      assert_received {:progress, {:drives, 1, 1}}
      metres = Enum.map(with_villages.towns, & &1.metres)
      assert metres == Enum.sort(metres)
      assert with_villages.searched == [{0, 8}]

      # One query for the villages along the stretch, one for their lodgings.
      assert [villages_query, lodgings_query] = queries()
      assert villages_query =~ ~s|["place"~"^(village)$"]|
      assert Enum.all?(lons(villages_query), &(&1 <= -20.0 and &1 >= -24.0))
      assert FakeOverpass.arounds(lodgings_query) == [[[-30.02, -23.0]]]
      assert_received {:progress, {:villages, 1, 1}}
      assert_received {:progress, {:lodgings, 1, 1}}

      # The village is a candidate like a town, and the split fits.
      plan = propose(with_villages, request(%{"min_lodgings" => "6"}))

      assert names(plan.split) == [
               {"Porto Teste", "Aldeia Teste"},
               {"Aldeia Teste", "Cais Teste"}
             ]

      assert plan.village_stretches == []

      # Left out, no split fits again, but that stretch was asked about.
      dropped = propose(with_villages, request(%{"min_lodgings" => "6"}), [], [201])
      assert {:error, {:no_fit, _, _, _, _}} = dropped.split
      assert dropped.village_stretches == []

      # With a higher bar the stretch runs to the destination: only the part
      # past D is still to ask about.
      higher = propose(with_villages, request(%{"min_lodgings" => "9"}))
      assert higher.village_stretches == [{8, 12}]
      assert {:ok, again} = Planner.find_villages(with_villages, higher.village_stretches)
      assert Enum.find(again.towns, &(&1.id == 202)).lodgings == 9
      assert [villages_query, _lodgings_query] = queries()
      assert Enum.all?(lons(villages_query), &(&1 <= -24.0 and &1 >= -26.0))
    end

    test "names Overpass when the villages do not come" do
      found = found()
      plan = propose(found, request(%{"min_lodgings" => "6"}))
      FakeOverpass.start!(fn _ -> {504, "timeout"} end)

      assert Planner.find_villages(found, plan.village_stretches) ==
               {:error, {:overpass, :unavailable}}
    end

    test "names OSRM when the drives into the villages do not come (#210)" do
      found = found()
      plan = propose(found, request(%{"min_lodgings" => "6"}))
      FakeOsrm.start!(fn _ -> {503, "busy"} end, fn _ -> {503, "busy"} end)

      assert Planner.find_villages(found, plan.village_stretches) ==
               {:error, {:osrm, :unavailable}}
    end
  end

  describe "create_planned_trip/3" do
    setup do
      {owner, _} = owner_fixture()
      %{scope: Scope.for_user(owner), owner: owner}
    end

    test "stores the trip, its places with their roads, the days, legs and stops at once", %{
      scope: scope
    } do
      plan = propose(found(), request(), [102])
      {:ok, days} = plan.split

      assert {:ok, trip} = Trips.create_planned_trip(scope, plan.trip, days)
      trip = Trips.get_trip(scope, trip.id)

      assert {trip.name, trip.departure_date, trip.time_zone} ==
               {"Viagem planejada", ~D[2030-03-20], "Etc/UTC"}

      assert Trips.Trip.split_limits(trip).max_drive_minutes == 370
      assert length(trip.overnight_places) == 4
      assert length(trip.days) == 3

      # The stored trip proposes the same split, already applied.
      assert {:ok, again} = Trips.day_split(trip)
      assert Enum.all?(again, &(&1.action == :same))

      # Each leg's road comes from its stretch, without asking OSRM (its
      # address here refuses every request).
      for day <- trip.days, leg <- day.legs do
        assert :ok = perform_job(RouteLeg, %{leg_id: leg.id})
      end

      trip = Trips.get_trip(scope, trip.id)
      assert Enum.all?(for(day <- trip.days, leg <- day.legs, do: Leg.road(leg)), & &1)

      # The history tells how it was built.
      actions = for change <- Trips.list_changes(scope, trip), do: change.action
      assert "applied" in actions
      assert "added" in actions
    end

    test "writes nothing when the plan no longer splits as shown, or for a reader", %{
      scope: scope,
      owner: owner
    } do
      plan = propose(found(), request())
      {:ok, [day | rest]} = plan.split
      shown = [%{day | drive_end: ~T[16:00:00]} | rest]

      assert Trips.create_planned_trip(scope, plan.trip, shown) == {:error, :changed}
      assert Trips.list_trips(scope) == []

      {reader, _} = reader_fixture(owner)
      {:ok, days} = plan.split

      assert Trips.create_planned_trip(Scope.for_user(reader), plan.trip, days) ==
               {:error, :forbidden}

      assert Trips.list_trips(scope) == []
    end
  end
end
