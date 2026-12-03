defmodule Overlander.Repo.Migrations.CreateHubRestartRequests do
  use Ecto.Migration

  def change do
    # The owner's requests to restart a process on the car hub (#82, ADR 0023):
    # who, when, which tile, the hub's reply. The id travels to the hub and back.
    create table(:hub_restart_requests, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :device, :string, null: false
      # The health tile it was asked from (a contract source).
      add :source, :string, null: false
      # The hub process it names: the source's runner, or "uplink".
      add :target, :string, null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      # ok, unknown_source or refused; null until the hub answers.
      add :result, :string
      add :replied_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:hub_restart_requests, [:device, :target, :inserted_at])
    create index(:hub_restart_requests, [:inserted_at])
  end
end
