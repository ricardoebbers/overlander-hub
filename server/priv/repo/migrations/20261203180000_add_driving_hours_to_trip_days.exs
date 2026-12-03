defmodule Overlander.Repo.Migrations.AddDrivingHoursToTripDays do
  use Ecto.Migration

  # Local times in the trip's time zone; blank means the start or the end of the day.
  def change do
    alter table(:trip_days) do
      add :drive_start, :time
      add :drive_end, :time
    end
  end
end
