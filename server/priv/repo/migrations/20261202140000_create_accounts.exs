defmodule Overlander.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :name, :string, null: false
      add :role, :string, null: false
      add :status, :string, null: false, default: "active"
      # Random id handed to authenticators; lets a passkey find its user without a username.
      add :webauthn_handle, :binary, null: false

      # Access profile (US-02).
      add :location_precision, :string, null: false, default: "exact"
      add :location_delay, :string, null: false, default: "live"
      add :can_live_video, :boolean, null: false, default: false
      add :can_album, :boolean, null: false, default: false
      add :can_chat, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:webauthn_handle])

    # At most one owner.
    create unique_index(:users, [:role], where: "role = 'owner'", name: :users_single_owner)

    create table(:user_passkeys) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :credential_id, :binary, null: false
      add :cose_key, :binary, null: false
      add :sign_count, :bigint, null: false, default: 0
      add :aaguid, :binary
      add :label, :string, null: false
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_passkeys, [:credential_id])
    create index(:user_passkeys, [:user_id])

    create table(:user_sessions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:user_sessions, [:token_hash])
    create index(:user_sessions, [:user_id])

    create table(:invites) do
      add :token_hash, :binary, null: false
      add :role, :string, null: false
      add :template, :string, null: false
      add :name_hint, :string
      # Set when the invite adds a passkey to an existing person (lost phone).
      add :user_id, references(:users, on_delete: :delete_all)
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :expires_at, :utc_datetime, null: false
      add :used_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:invites, [:token_hash])
  end
end
