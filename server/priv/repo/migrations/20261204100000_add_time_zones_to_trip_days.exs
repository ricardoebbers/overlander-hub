defmodule Overlander.Repo.Migrations.AddTimeZonesToTripDays do
  use Ecto.Migration

  # Nullable, no default: existing days read as the trip's time zone, and no row is rewritten.
  def change do
    alter table(:trip_days) do
      add :time_zone, :string
      add :end_time_zone, :string
    end
  end
end
