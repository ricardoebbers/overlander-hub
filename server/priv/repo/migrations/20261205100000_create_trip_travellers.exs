defmodule Overlander.Repo.Migrations.CreateTripTravellers do
  use Ecto.Migration

  def change do
    # Who travels: a person, the pet or the car, by name (#106).
    create table(:trip_travellers) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :type, :string, null: false
      add :name, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:trip_travellers, [:trip_id, :type, :name])
  end
end
