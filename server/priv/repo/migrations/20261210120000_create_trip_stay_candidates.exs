defmodule Overlander.Repo.Migrations.CreateTripStayCandidates do
  use Ecto.Migration

  def change do
    # Places the owner compares for the stay that starts on a day (#120).
    create table(:trip_stay_candidates) do
      add :day_id, references(:trip_days, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :lat, :float, null: false
      add :lon, :float, null: false
      add :nights, :integer, null: false, default: 1
      add :address, :string
      add :phone, :string
      add :booking_url, :text
      add :rating, :float
      add :reviews, :integer
      add :price_per_night, :decimal
      add :currency, :string
      add :pet_policy, :text
      add :parking, :text
      add :air_conditioning, :boolean, null: false, default: false
      add :centre_km, :float
      add :notes, :text
      add :favourite, :boolean, null: false, default: false
      add :checked_on, :date
      add :supermarkets, {:array, :map}, null: false, default: []

      timestamps(type: :utc_datetime)
    end

    create index(:trip_stay_candidates, [:day_id])

    # The candidate a stay was picked from; removing the candidate keeps the stay.
    alter table(:trip_lodgings) do
      add :stay_candidate_id, references(:trip_stay_candidates, on_delete: :nilify_all)
    end

    create index(:trip_lodgings, [:stay_candidate_id])
  end
end
