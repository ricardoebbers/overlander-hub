defmodule Overlander.Repo.Migrations.DropLocationProfile do
  use Ecto.Migration

  # Readers are a shortlist the owner approved: everyone sees the dashboard
  # live and exact (#153). Rolling back puts everyone back on live and exact.
  def change do
    alter table(:users) do
      remove :location_precision, :string, null: false, default: "exact"
      remove :location_delay, :string, null: false, default: "live"
    end
  end
end
