defmodule Overlander.Repo.Migrations.CreateNotifications do
  use Ecto.Migration

  def change do
    # A person's Pushover user key, confirmed by a code sent to it (the only
    # channel so far). Only the code's SHA-256 is stored.
    create table(:notification_channels) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :address, :string, null: false
      add :code_hash, :binary
      add :code_sent_at, :utc_datetime
      add :code_attempts, :integer, null: false, default: 0
      add :confirmed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:notification_channels, [:user_id])

    # What a person wants to hear about, and when to be left alone.
    create table(:notification_settings) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :alert_critical, :boolean, null: false, default: true
      add :alert_warning, :boolean, null: false, default: true
      add :quiet_from, :time
      add :quiet_until, :time
      add :time_zone, :string, null: false, default: "America/Sao_Paulo"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:notification_settings, [:user_id])

    # Delivery log: one row per alert raise and person.
    create table(:notification_deliveries) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :alert_id, references(:alerts, on_delete: :delete_all), null: false
      add :channel_id, references(:notification_channels, on_delete: :nilify_all)
      add :severity, :string, null: false
      add :status, :string, null: false, default: "queued"
      add :error, :string
      add :sent_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:notification_deliveries, [:alert_id, :user_id])
    create index(:notification_deliveries, [:inserted_at])
  end
end
