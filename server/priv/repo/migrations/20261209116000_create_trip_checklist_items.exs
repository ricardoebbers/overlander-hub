defmodule Overlander.Repo.Migrations.CreateTripChecklistItems do
  use Ecto.Migration

  def change do
    # The trip's "before departure" list (#116, ADR 0015). A deadline counts
    # from a date, the departure or a trip day; removing that day keeps the
    # item and clears `day_id`, so it shows that its day is gone.
    create table(:trip_checklist_items) do
      add :trip_id, references(:trips, on_delete: :delete_all), null: false
      add :label, :string, size: 200, null: false
      add :category, :string, null: false
      add :done, :boolean, null: false, default: false
      add :deadline, :string
      add :date, :date
      add :from_date, :date
      add :days_before, :integer
      add :from_days_before, :integer
      add :day_id, references(:trip_days, on_delete: :nilify_all)
      # Set when the owner removes the item; clearing it restores the item.
      add :removed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:trip_checklist_items, [:trip_id])
    create index(:trip_checklist_items, [:day_id])
  end
end
