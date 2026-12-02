defmodule Overlander.Repo.Migrations.CreateAlerts do
  use Ecto.Migration

  # Starting rules (AL-01). The owner tunes thresholds, duration and on/off on
  # /alerts; rules are not added or removed there, so these are all of them.
  @rules [
    %{
      key: "power_station_low",
      source: "bluetti",
      field: "soc_pct",
      comparison: "below",
      warning_at: 20.0,
      critical_at: 10.0,
      min_duration_s: 120,
      mode: "any"
    },
    %{
      key: "phone_battery_low",
      source: "iphone",
      field: "battery_pct",
      comparison: "below",
      warning_at: 20.0,
      critical_at: 10.0,
      min_duration_s: 300,
      mode: "any"
    },
    %{
      key: "starlink_latency_high",
      source: "starlink",
      field: "latency_ms",
      comparison: "above",
      warning_at: 800.0,
      critical_at: nil,
      min_duration_s: 300,
      mode: "any"
    },
    %{
      key: "fuel_low",
      source: "obd",
      field: "fuel_pct",
      comparison: "below",
      warning_at: 15.0,
      critical_at: 8.0,
      min_duration_s: 60,
      mode: "road"
    },
    %{
      key: "car_battery_low",
      source: "obd",
      field: "voltage_v",
      comparison: "below",
      warning_at: 12.0,
      critical_at: 11.6,
      min_duration_s: 300,
      mode: "parked"
    }
  ]

  def up do
    create table(:alert_rules) do
      add :key, :string, null: false
      add :source, :string, null: false
      add :field, :string, null: false
      add :comparison, :string, null: false
      add :warning_at, :float, null: false
      add :critical_at, :float
      add :min_duration_s, :integer, null: false
      add :mode, :string, null: false
      add :enabled, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:alert_rules, [:key])

    create table(:alerts) do
      add :rule_id, references(:alert_rules, on_delete: :delete_all), null: false
      add :severity, :string, null: false
      add :value, :float, null: false
      add :raised_at, :utc_datetime_usec, null: false
      add :last_raised_at, :utc_datetime_usec, null: false
      add :acknowledged_at, :utc_datetime
      add :resolved_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    # At most one open alert per rule.
    create unique_index(:alerts, [:rule_id], where: "resolved_at IS NULL", name: :alerts_one_open)

    flush()

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    repo().insert_all(
      "alert_rules",
      Enum.map(@rules, &Map.merge(&1, %{enabled: true, inserted_at: now, updated_at: now}))
    )
  end

  def down do
    drop table(:alerts)
    drop table(:alert_rules)
  end
end
