defmodule Overlander.Repo.Migrations.CreateHealthExpectedStates do
  use Ecto.Migration

  def change do
    # What the owner says the car is doing (driving, parked, hotel). Each choice
    # is a new row; the latest one counts.
    create table(:health_expected_states) do
      add :state, :string, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end
end
