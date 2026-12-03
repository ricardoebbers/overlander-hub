defmodule Overlander.Repo.Migrations.AddRoadFiguresToTripLegs do
  use Ecto.Migration

  # A leg's road distance (metres) and driving time (seconds) from the same
  # OSRM reply as its route (#112), valid for the stops `route_key` names.
  def up do
    alter table(:trip_legs) do
      add :route_metres, :integer
      add :route_seconds, :integer
    end

    # Roads found before this have no figures: queue Overlander.Trips.RouteLeg
    # for each, which asks again for a road without them. Maps keep drawing
    # the road meanwhile.
    execute("""
    INSERT INTO oban_jobs (worker, queue, args)
    SELECT 'Overlander.Trips.RouteLeg', 'routes', jsonb_build_object('leg_id', id)
    FROM trip_legs WHERE route IS NOT NULL
    """)
  end

  def down do
    alter table(:trip_legs) do
      remove :route_metres
      remove :route_seconds
    end
  end
end
