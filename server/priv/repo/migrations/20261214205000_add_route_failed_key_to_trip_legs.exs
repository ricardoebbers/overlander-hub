defmodule Overlander.Repo.Migrations.AddRouteFailedKeyToTripLegs do
  use Ecto.Migration

  # The stops (as `route_key` names them) whose road OSRM could not be asked
  # for (#205): an outage, a refusal or a reply that failed the checks. The
  # trip editor says so, with a way to ask again, instead of "being looked up"
  # for the two weeks Overlander.Trips.RouteLeg keeps retrying.
  def up do
    alter table(:trip_legs) do
      add :route_failed_key, :string
    end

    # A leg whose job gave up before this would say "being looked up" for good:
    # queue Overlander.Trips.RouteLeg for each leg with two stops or more of a
    # trip not finished, unless one is queued already. The job asks nothing
    # for a road already known.
    execute("""
    INSERT INTO oban_jobs (worker, queue, args)
    SELECT 'Overlander.Trips.RouteLeg', 'routes', jsonb_build_object('leg_id', s.leg_id)
    FROM trip_stops s
    JOIN trip_legs l ON l.id = s.leg_id
    JOIN trip_days d ON d.id = l.day_id
    JOIN trips t ON t.id = d.trip_id
    WHERE t.state <> 'finished'
      AND NOT EXISTS (
        SELECT 1 FROM oban_jobs j
        WHERE j.worker = 'Overlander.Trips.RouteLeg'
          AND j.state IN ('available', 'scheduled', 'executing', 'retryable')
          AND j.args->>'leg_id' = s.leg_id::text
      )
    GROUP BY s.leg_id HAVING count(*) >= 2
    """)
  end

  def down do
    alter table(:trip_legs) do
      remove :route_failed_key
    end
  end
end
