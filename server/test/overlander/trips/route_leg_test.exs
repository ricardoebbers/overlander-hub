defmodule Overlander.Trips.RouteLegTest do
  # Not async: the fake OSRM changes shared config.
  use Overlander.DataCase, async: false
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.FakeOsrm
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, RoadRoute, RouteLeg}

  # Made-up stops and road in open ocean.
  @road [[-30.5, -20.25], [-30.7, -20.4], [-30.9, -20.8], [-31.0, -21.0]]

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho teste"})
    %{scope: scope, owner: owner, trip: trip, day: day, leg: leg}
  end

  defp add_stops(scope, leg) do
    {:ok, a} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.5, -20.25"}))
    {:ok, b} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-31, -21"}))
    {a, b}
  end

  defp road(leg_id), do: Leg |> Repo.get!(leg_id) |> Repo.preload(:stops) |> Leg.road()
  defp drive(leg_id), do: Leg |> Repo.get!(leg_id) |> Repo.preload(:stops) |> Leg.drive()

  defp run(leg_id), do: perform_job(RouteLeg, %{leg_id: leg_id})

  test "every change to a leg's stops asks for its road again, never twice while queued",
       %{scope: scope, leg: leg} do
    {a, b} = add_stops(scope, leg)
    assert [_] = all_enqueued(worker: RouteLeg, args: %{leg_id: leg.id}, queue: :routes)

    for change <- [
          fn -> Trips.update_item(scope, a, %{coordinates: "-30.6, -20.3"}) end,
          fn -> Trips.move_item(scope, b, 1) end,
          fn -> Trips.delete_item(scope, a) end
        ] do
      Repo.delete_all(Oban.Job)
      change.()
      assert_enqueued(worker: RouteLeg, args: %{leg_id: leg.id})
    end

    # Saving a leg's name leaves its road alone.
    Repo.delete_all(Oban.Job)
    {:ok, _} = Trips.update_item(scope, Repo.get!(Leg, leg.id), %{name: "Outro nome"})
    refute_enqueued(worker: RouteLeg)
  end

  test "stores the road found for the stops with its distance and time, and drops them when they change",
       %{scope: scope, trip: trip, leg: leg} do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    RouteLeg.subscribe(trip.id)
    {a, _b} = add_stops(scope, leg)
    assert road(leg.id) == nil
    assert drive(leg.id) == :unknown

    assert :ok = run(leg.id)
    assert_received {:osrm_request, "-20.25,-30.5;-21.0,-31.0", _, _, _}
    assert road(leg.id) == @road
    # FakeOsrm.route/1's 1000.0 m and 60.0 s, from the same request.
    assert drive(leg.id) == {1000, 60}
    # An open trip editor hears of it.
    assert_received {:routed, leg_id} when leg_id == leg.id

    # Known for these stops: not asked again.
    assert :ok = run(leg.id)
    refute_received {:osrm_request, _, _, _, _}

    # Moved stop: straight lines and no figures until the new road is found.
    {:ok, _} = Trips.update_item(scope, a, %{coordinates: "-30.6, -20.3"})
    assert road(leg.id) == nil
    assert drive(leg.id) == :unknown
    assert :ok = run(leg.id)
    assert_received {:osrm_request, "-20.3,-30.6;-21.0,-31.0", _, _, _}
    assert road(leg.id) == @road
  end

  test "a road stored before its distance and time were is asked for again, and not reused",
       %{scope: scope, day: day, leg: leg} do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    add_stops(scope, leg)
    {:ok, twin} = Trips.add_leg(scope, day, %{name: "Mesmas paradas"})
    add_stops(scope, twin)

    key =
      Leg |> Repo.get!(leg.id) |> Repo.preload(:stops) |> Map.fetch!(:stops) |> RoadRoute.key()

    for id <- [leg.id, twin.id],
        do:
          Repo.update_all(from(l in Leg, where: l.id == ^id), set: [route: @road, route_key: key])

    # The map keeps the road; the figures wait for the job.
    assert road(leg.id) == @road
    assert drive(leg.id) == :unknown

    assert :ok = run(leg.id)
    assert_received {:osrm_request, _, _, _, _}
    assert drive(leg.id) == {1000, 60}

    assert :ok = run(twin.id)
    refute_received {:osrm_request, _, _, _, _}
    assert drive(twin.id) == {1000, 60}
  end

  test "asks nothing for a leg with fewer than two stops", %{scope: scope, leg: leg} do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs())

    assert :ok = run(leg.id)
    assert :ok = run(-1)
    refute_received {:osrm_request, _, _, _, _}
    assert road(leg.id) == nil
  end

  test "an outage keeps straight lines, is kept on the leg and told to the page, and is retried",
       %{scope: scope, trip: trip, leg: leg} do
    FakeOsrm.start!(fn _ -> {503, "busy"} end)
    RouteLeg.subscribe(trip.id)
    {a, _b} = add_stops(scope, leg)

    assert {:error, :unavailable} = run(leg.id)
    assert road(leg.id) == nil
    assert drive(leg.id) == :failed
    assert_received {:routed, leg_id} when leg_id == leg.id

    # Other stops are looked up afresh: the outage was for the old ones.
    {:ok, _} = Trips.update_item(scope, a, %{coordinates: "-30.6, -20.3"})
    assert drive(leg.id) == :unknown
    assert {:error, :unavailable} = run(leg.id)
    assert drive(leg.id) == :failed

    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    assert :ok = run(leg.id)
    assert road(leg.id) == @road
    assert drive(leg.id) == {1000, 60}
  end

  test "after an outage the owner asks again at once, not after Oban's backoff",
       %{scope: scope, owner: owner, leg: leg} do
    FakeOsrm.start!(fn _ -> {503, "busy"} end)
    add_stops(scope, leg)
    assert {:error, :unavailable} = run(leg.id)

    # The job waits for its next attempt.
    Repo.update_all(Oban.Job,
      set: [state: "retryable", scheduled_at: DateTime.add(DateTime.utc_now(), 3600)]
    )

    {reader, _} = reader_fixture(owner)
    assert {:error, :forbidden} = Trips.retry_route(Scope.for_user(reader), leg)
    assert drive(leg.id) == :failed

    assert :ok = Trips.retry_route(scope, leg)
    assert drive(leg.id) == :unknown
    assert [job] = all_enqueued(worker: RouteLeg, args: %{leg_id: leg.id})
    assert job.state == "available"
    assert DateTime.compare(job.scheduled_at, DateTime.utc_now()) != :gt

    # Without a job waiting (it gave up and was pruned), one is queued.
    Repo.delete_all(Oban.Job)
    assert :ok = Trips.retry_route(scope, leg)
    assert [_] = all_enqueued(worker: RouteLeg, args: %{leg_id: leg.id})
  end

  test "OSRM's answer that there is no road is kept, so it is not asked again",
       %{scope: scope, leg: leg} do
    FakeOsrm.start!(fn _ -> {400, ~s({"code":"NoRoute"})} end)
    add_stops(scope, leg)

    assert :ok = run(leg.id)
    assert_received {:osrm_request, _, _, _, _}
    assert :ok = run(leg.id)
    refute_received {:osrm_request, _, _, _, _}
    assert road(leg.id) == nil
    assert drive(leg.id) == :no_road
  end

  test "an imported trip asks for each leg's road, reusing roads already known",
       %{scope: scope, trip: trip, leg: leg} do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    add_stops(scope, leg)
    assert :ok = run(leg.id)
    assert_received {:osrm_request, _, _, _, _}

    export = scope |> Trips.get_trip(trip.id) |> Trips.export_trip() |> Jason.encode!()
    refute export =~ "-30.7"

    Repo.delete_all(Oban.Job)
    {:ok, imported} = Trips.import_trip(scope, Jason.decode!(export))
    [%{legs: [copy]}] = imported.days
    assert [_] = all_enqueued(worker: RouteLeg, args: %{leg_id: copy.id})

    assert :ok = run(copy.id)
    refute_received {:osrm_request, _, _, _, _}
    assert road(copy.id) == @road
    assert drive(copy.id) == {1000, 60}
  end
end
