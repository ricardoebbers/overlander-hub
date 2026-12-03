defmodule Overlander.Repo.Migrations.AddReplacedCodeHashToNotificationChannels do
  use Ecto.Migration

  # The waiting code a new send replaced (two tabs, #195): typed afterwards on
  # Pushover's form, it is answered as replaced, not as a wrong code. Only its
  # SHA-256 is stored, like the code's.
  def change do
    alter table(:notification_channels) do
      add :replaced_code_hash, :binary
    end
  end
end
