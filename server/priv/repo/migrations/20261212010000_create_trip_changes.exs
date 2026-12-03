defmodule Overlander.Repo.Migrations.CreateTripChanges do
  use Ecto.Migration

  def change do
    # A trip's history (#10, ADR 0021): one line per change the owner made,
    # written in the same transaction as the change. A removal keeps what it
    # took away (`snapshot`), so it can be undone. The history goes with the
    # trip.
    create table(:trip_changes) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      # Nil for the ticker that starts a trip, or once the person is removed.
      add :user_id, references(:users, on_delete: :nilify_all)
      add :item_type, :string, null: false
      add :item_id, :bigint
      # What the item was called and the day it was on, as they were then.
      add :label, :text
      add :day, :integer
      add :action, :string, null: false
      add :diff, :map
      add :snapshot, :map
      add :undone_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:trip_changes, [:trip_id, :id])
    create index(:trip_changes, [:user_id])
  end
end
