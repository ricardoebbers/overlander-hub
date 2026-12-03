defmodule Overlander.Trips.AutostartTest do
  use Overlander.DataCase, async: false

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Overlander.Accounts.Scope
  alias Overlander.Trips
  alias Overlander.Trips.Trip

  test "starts a trip whose departure has passed, on its first tick" do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    due = trip_fixture(scope, %{departure_date: Date.add(Date.utc_today(), -1)})
    later = trip_fixture(scope, %{name: "later", departure_date: Date.add(Date.utc_today(), 30)})

    # Created before its departure, as a trip that autostart may start.
    Repo.update_all(from(t in Trip, where: t.id == ^due.id),
      set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -2, :day)]
    )

    pid = start_supervised!({Trips.Autostart, every_ms: 60_000})
    Sandbox.allow(Repo, self(), pid)
    send(pid, :tick)
    _ = :sys.get_state(pid)

    assert Trips.get_trip(scope, due.id).state == "in_progress"
    assert Trips.get_trip(scope, later.id).state == "planned"
  end

  test "survives a failing tick" do
    pid = start_supervised!({Trips.Autostart, every_ms: 60_000})
    # No sandbox access for the ticker: its query raises, and it must keep running.
    send(pid, :tick)
    assert %{every: 60_000} = :sys.get_state(pid)
  end
end
