defmodule Overlander.Repo.Migrations.RememberOlderReplacedCodes do
  use Ecto.Migration

  # Every waiting Pushover code a new send replaced, newest first, up to 5
  # (#206), instead of only the last one (#195): typed afterwards, each is
  # answered as replaced, not as a wrong code. Only their SHA-256 is stored,
  # like the code's.
  def up do
    alter table(:notification_channels) do
      add :replaced_code_hashes, {:array, :binary}, null: false, default: []
    end

    execute """
    UPDATE notification_channels SET replaced_code_hashes = ARRAY[replaced_code_hash]
    WHERE replaced_code_hash IS NOT NULL
    """

    alter table(:notification_channels) do
      remove :replaced_code_hash
    end
  end

  # Rolling back keeps only the newest replaced code of each channel.
  def down do
    alter table(:notification_channels) do
      add :replaced_code_hash, :binary
    end

    execute "UPDATE notification_channels SET replaced_code_hash = replaced_code_hashes[1]"

    alter table(:notification_channels) do
      remove :replaced_code_hashes
    end
  end
end
