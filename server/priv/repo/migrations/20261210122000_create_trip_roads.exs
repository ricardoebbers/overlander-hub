defmodule Overlander.Repo.Migrations.CreateTripRoads do
  use Ecto.Migration

  def change do
    # The roads a day uses, in order, as the owner fills them in from the
    # sources they trust (#122); nothing fills them on its own.
    create table(:trip_roads) do
      add :day_id, references(:trip_days, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :name, :string, null: false
      add :distance_km, :float
      add :dual_carriageway_pct, :integer
      add :toll, :string
      add :operator, :string
      add :surface, :string
      add :state, :string, null: false
      add :notes, :text
      add :sources, {:array, :text}, null: false, default: []
      add :checked_on, :date

      timestamps(type: :utc_datetime)
    end

    # Positions are unique per day, checked at commit so a reorder can renumber freely.
    execute(
      "ALTER TABLE trip_roads ADD CONSTRAINT trip_roads_position_unique UNIQUE (day_id, position) DEFERRABLE INITIALLY DEFERRED",
      "ALTER TABLE trip_roads DROP CONSTRAINT trip_roads_position_unique"
    )

    # How many days a road's information counts before the editor asks to check it again.
    alter table(:trips) do
      add :road_check_days, :integer, null: false, default: 30
    end
  end
end
