defmodule Overlander.Repo.Migrations.AddRoadRouteToTripLegs do
  use Ecto.Migration

  def change do
    # The road between a leg's stops (#145): [lat, lon] pairs from OSRM, and the
    # key of the stops it was asked for. Pages draw it only while the key still
    # matches the leg's stops; null route with a key: OSRM found no road.
    alter table(:trip_legs) do
      add :route, {:array, :float}
      add :route_key, :string
    end
  end
end
