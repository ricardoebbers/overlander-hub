defmodule Overlander.Repo.Migrations.AddTripNotifications do
  use Ecto.Migration

  # Trip start and end (#144), the first notification readers may get: a
  # delivery is about an alert or, with `kind` trip_started/trip_finished,
  # about a trip. People opt in.
  def change do
    alter table(:notification_deliveries) do
      add :kind, :string, null: false, default: "alert"
      add :trip_id, references(:trips, on_delete: :delete_all)
      modify :alert_id, :bigint, null: true, from: {:bigint, null: false}
      modify :severity, :string, null: true, from: {:string, null: false}
    end

    create index(:notification_deliveries, [:trip_id, :user_id])

    alter table(:notification_settings) do
      add :trip_start_end, :boolean, null: false, default: false
    end
  end
end
