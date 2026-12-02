defmodule Overlander.Repo.Migrations.CreateIngestTokens do
  use Ecto.Migration

  def change do
    # SG-04: one revocable token per sending device (the phone's Overland app).
    # Only the SHA-256 of the token is stored; the raw token is shown once.
    create table(:ingest_tokens) do
      add :name, :string, null: false
      add :device, :string, null: false
      # Contract `stream` for every reading sent with this token.
      add :stream, :string, null: false
      add :token_hash, :binary, null: false
      add :last_used_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:ingest_tokens, [:token_hash])
    create unique_index(:ingest_tokens, [:stream])
    create index(:ingest_tokens, [:device])
  end
end
