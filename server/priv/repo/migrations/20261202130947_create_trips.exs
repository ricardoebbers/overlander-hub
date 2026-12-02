defmodule Overlander.Repo.Migrations.CreateTrips do
  use Ecto.Migration

  def change do
    create table(:trips) do
      add :name, :string, null: false
      # Departure is local to the origin; both parts stay optional until the date is decided.
      add :departure_date, :date
      add :departure_time, :time
      add :time_zone, :string, null: false
      add :state, :string, null: false, default: "planned"
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create table(:trip_days) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :title, :string
      add :notes, :text

      timestamps(type: :utc_datetime)
    end

    create table(:trip_legs) do
      add :day_id, references(:trip_days, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :name, :string, null: false
      add :notes, :text

      timestamps(type: :utc_datetime)
    end

    create table(:trip_stops) do
      add :leg_id, references(:trip_legs, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :name, :string, null: false
      add :kind, :string, null: false
      add :lat, :float, null: false
      add :lon, :float, null: false
      add :notes, :text

      timestamps(type: :utc_datetime)
    end

    # Positions are unique per parent, checked at commit so a reorder can renumber freely.
    for {table, parent} <- [trip_days: :trip_id, trip_legs: :day_id, trip_stops: :leg_id] do
      execute(
        "ALTER TABLE #{table} ADD CONSTRAINT #{table}_position_unique UNIQUE (#{parent}, position) DEFERRABLE INITIALLY DEFERRED",
        "ALTER TABLE #{table} DROP CONSTRAINT #{table}_position_unique"
      )
    end
  end
end
