defmodule Overlander.Accounts.Invite do
  @moduledoc """
  A one-time link that lets someone create a passkey. It either creates a new
  person (`user_id` nil) or adds a passkey to an existing one (lost device).
  Only the SHA-256 of the link token is stored.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Accounts.User

  @type t :: %__MODULE__{}

  @templates ~w(owner esposa amigo custom)

  schema "invites" do
    field :token_hash, :binary
    field :role, :string
    field :template, :string
    field :name_hint, :string
    field :expires_at, :utc_datetime
    field :used_at, :utc_datetime
    field :revoked_at, :utc_datetime

    belongs_to :user, User
    belongs_to :created_by, User

    timestamps(type: :utc_datetime)
  end

  def templates, do: @templates

  @doc false
  def changeset(invite, attrs) do
    invite
    |> cast(attrs, [
      :token_hash,
      :role,
      :template,
      :name_hint,
      :expires_at,
      :user_id,
      :created_by_id
    ])
    |> validate_required([:token_hash, :role, :template, :expires_at])
    |> validate_inclusion(:role, User.roles())
    |> validate_inclusion(:template, @templates)
    |> validate_length(:name_hint, max: 80)
  end

  @doc "Whether the invite can still be used at `now`."
  @spec usable?(t(), DateTime.t()) :: boolean()
  def usable?(%__MODULE__{} = invite, now) do
    is_nil(invite.used_at) and is_nil(invite.revoked_at) and
      DateTime.compare(invite.expires_at, now) == :gt
  end
end
