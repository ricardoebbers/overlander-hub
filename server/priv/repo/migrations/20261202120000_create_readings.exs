defmodule Overlander.Repo.Migrations.CreateReadings do
  use Ecto.Migration

  def change do
    create table(:readings) do
      add :device, :string, null: false
      add :seq, :bigint, null: false
      add :source, :string, null: false
      add :type, :string, null: false
      add :ts, :utc_datetime_usec, null: false
      add :data, :map, null: false, default: %{}
      add :contract_version, :integer, null: false

      timestamps(type: :utc_datetime_usec, inserted_at: :received_at, updated_at: false)
    end

    # TR-03: a reading is identified by the device that produced it and its sequence.
    create unique_index(:readings, [:device, :seq])
    create index(:readings, [:source, :ts])
    create index(:readings, [:device, :ts])
  end
end
