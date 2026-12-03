defmodule Overlander.Repo.Migrations.AddDailyListsToTripChecklistItems do
  use Ecto.Migration

  def change do
    # The daily lists (#29, ADR 0017) share the "before departure" table. A
    # daily row is a tick on one day: `day_id` is that day and `label` the
    # template's English text, once per day.
    alter table(:trip_checklist_items) do
      add :applies_to, :string, null: false, default: "before_departure"
    end

    create unique_index(:trip_checklist_items, [:day_id, :label],
             where: "applies_to <> 'before_departure'",
             name: :trip_checklist_items_daily_index
           )
  end
end
