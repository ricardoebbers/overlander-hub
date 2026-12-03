defmodule Overlander.Trips.RouteLegTest do
  # Not async: the fake OSRM changes shared config.
  use Overlander.DataCase, async: false
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.FakeOsrm
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, RouteLeg}

  # Made-up stops and road in open ocean.
  @road [[-30.5, -20.25], [-30.7, -20.4], [-30.9, -20.8], [-31.0, -21.0]]

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho teste"})
    %{scope: scope, trip: trip, leg: leg}
  end

  defp add_stops(scope, leg) do
    {:ok, a} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.5, -20.25"}))
    {:ok, b} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-31, -21"}))
    {a, b}
  end

  defp road(leg_id), do: Leg |> Repo.get!(leg_id) |> Repo.preload(:stops) |> Leg.road()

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

  test "stores the road found for the stops, and drops it when they change",
       %{scope: scope, leg: leg} do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    {a, _b} = add_stops(scope, leg)
    assert road(leg.id) == nil

    assert :ok = run(leg.id)
    assert_received {:osrm_request, "-20.25,-30.5;-21.0,-31.0", _, _, _}
    assert road(leg.id) == @road

    # Known for these stops: not asked again.
    assert :ok = run(leg.id)
    refute_received {:osrm_request, _, _, _, _}

    # Moved stop: straight lines until the new road is found.
    {:ok, _} = Trips.update_item(scope, a, %{coordinates: "-30.6, -20.3"})
    assert road(leg.id) == nil
    assert :ok = run(leg.id)
    assert_received {:osrm_request, "-20.3,-30.6;-21.0,-31.0", _, _, _}
    assert road(leg.id) == @road
  end

  test "asks nothing for a leg with fewer than two stops", %{scope: scope, leg: leg} do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs())

    assert :ok = run(leg.id)
    assert :ok = run(-1)
    refute_received {:osrm_request, _, _, _, _}
    assert road(leg.id) == nil
  end

  test "an outage keeps straight lines and is retried; nothing else breaks",
       %{scope: scope, leg: leg} do
    FakeOsrm.start!(fn _ -> {503, "busy"} end)
    add_stops(scope, leg)

    assert {:error, :unavailable} = run(leg.id)
    assert road(leg.id) == nil

    FakeOsrm.start!(fn _ -> FakeOsrm.route(@road) end)
    assert :ok = run(leg.id)
    assert road(leg.id) == @road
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
  end
end
