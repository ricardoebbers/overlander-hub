defmodule Overlander.Repo.Migrations.CreateTripOvernightPlaces do
  use Ecto.Migration

  def change do
    # The places where the car could stop for the night, in order, from which
    # the editor proposes a split into days (#119, ADR 0019). Each holds the
    # road from the place before it, as a leg holds the road between its stops
    # (#145, #112): valid only for the points `route_key` names.
    create table(:trip_overnight_places) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :name, :string, null: false
      add :lat, :float, null: false
      add :lon, :float, null: false
      add :must_stop, :boolean, null: false, default: false
      add :route, {:array, :float}
      add :route_key, :string
      add :route_metres, :integer
      add :route_seconds, :integer

      timestamps(type: :utc_datetime)
    end

    # Unique per trip, checked at commit so a reorder can renumber freely.
    execute(
      "ALTER TABLE trip_overnight_places ADD CONSTRAINT trip_overnight_places_position_unique UNIQUE (trip_id, position) DEFERRABLE INITIALLY DEFERRED",
      "ALTER TABLE trip_overnight_places DROP CONSTRAINT trip_overnight_places_position_unique"
    )

    # The owner's limits for the split; null until they save them.
    alter table(:trips) do
      add :split_limits, :map
    end
  end
end
