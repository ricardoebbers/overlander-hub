defmodule Overlander.Repo.Migrations.AddTripDocumentsAndRequirements do
  use Ecto.Migration

  def change do
    # A paper the trip carries, for a person, the pet or the car.
    create table(:trip_documents) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :owner, :string, null: false
      add :owner_name, :string
      add :kind, :string, null: false
      add :valid_until, :date
      add :physical_location, :string

      timestamps(type: :utc_datetime)
    end

    create index(:trip_documents, [:trip_id])

    # A document kind a border day requires.
    create table(:trip_requirements) do
      add :day_id, references(:trip_days, on_delete: :delete_all), null: false
      add :document_kind, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:trip_requirements, [:day_id, :document_kind])
  end
end
