defmodule Overlander.Repo.Migrations.CreateTripHolidays do
  use Ecto.Migration

  def change do
    # The calendar a border day's expected wait is estimated from (#121): public
    # holidays and school-holiday periods, per country, as the owner keeps them.
    create table(:trip_holidays) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :country, :string, null: false
      add :kind, :string, null: false
      add :name, :string, null: false
      add :starts_on, :date, null: false
      # Nil for a single day.
      add :ends_on, :date

      timestamps(type: :utc_datetime)
    end

    create index(:trip_holidays, [:trip_id])

    # When the owner last checked that calendar.
    alter table(:trips) do
      add :holidays_checked_on, :date
    end

    # The countries a border day leaves and enters, as the owner names them,
    # until days know their country (#126).
    alter table(:trip_days) do
      add :leaving_country, :string
      add :entering_country, :string
    end
  end
end
