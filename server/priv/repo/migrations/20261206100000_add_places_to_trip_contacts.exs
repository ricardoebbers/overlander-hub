defmodule Overlander.Repo.Migrations.AddPlacesToTripContacts do
  use Ecto.Migration

  def change do
    # Where a contact is, to find the nearest help, and whether it never closes (#117).
    alter table(:trip_contacts) do
      add :lat, :float
      add :lon, :float
      add :open_24h, :boolean, null: false, default: false
    end
  end
end
