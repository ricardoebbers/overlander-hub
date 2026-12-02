defmodule Overlander.Repo.Migrations.AddLodgingsBorderDaysContacts do
  use Ecto.Migration

  def change do
    alter table(:trip_days) do
      add :is_border_day, :boolean, null: false, default: false
    end

    # The stay that starts on a day: check-in that day, check-out `nights` days later.
    create table(:trip_lodgings) do
      add :day_id, references(:trip_days, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :lat, :float, null: false
      add :lon, :float, null: false
      add :nights, :integer, null: false, default: 1
      add :check_in, :time
      add :check_out, :time
      add :address, :string
      add :phone, :string
      add :booking_url, :text
      add :pet_policy, :text
      add :parking, :text

      timestamps(type: :utc_datetime)
    end

    create unique_index(:trip_lodgings, [:day_id])

    create table(:trip_contacts) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :category, :string, null: false
      add :country, :string
      add :city, :string
      add :phone, :string
      add :notes, :text

      timestamps(type: :utc_datetime)
    end

    create index(:trip_contacts, [:trip_id])
  end
end
