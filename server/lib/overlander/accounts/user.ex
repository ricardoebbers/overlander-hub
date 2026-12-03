defmodule Overlander.Accounts.User do
  @moduledoc """
  A person who can see the trip. The owner edits everything; readers see the
  dashboard as the owner does (#153), what else their access profile allows
  (US-02), and edit only their own account.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @roles ~w(owner reader)
  @statuses ~w(active suspended)

  schema "users" do
    field :name, :string
    field :role, :string
    field :status, :string, default: "active"
    field :webauthn_handle, :binary, redact: true

    field :can_live_video, :boolean, default: false
    field :can_album, :boolean, default: false
    field :can_chat, :boolean, default: false
    field :locale, :string

    has_many :passkeys, Overlander.Accounts.Passkey

    timestamps(type: :utc_datetime)
  end

  @profile_fields ~w(can_live_video can_album can_chat)a

  def roles, do: @roles

  @doc "Fresh random WebAuthn user handle (64 bytes is the spec's maximum; 32 is plenty)."
  def new_webauthn_handle, do: :crypto.strong_rand_bytes(32)

  @doc "A new person created from an invite."
  def create_changeset(user, attrs) do
    user
    |> cast(attrs, [:name, :role, :webauthn_handle | @profile_fields])
    |> validate_name()
    |> validate_required([:role, :webauthn_handle])
    |> validate_inclusion(:role, @roles)
    |> unique_constraint(:role,
      name: :users_single_owner,
      message: dgettext_noop("errors", "already has an owner")
    )
  end

  @doc "Name change, by the person or the owner."
  def name_changeset(user, attrs) do
    user |> cast(attrs, [:name]) |> validate_name()
  end

  @doc "Access profile change, by the owner only."
  def profile_changeset(user, attrs) do
    user |> cast(attrs, @profile_fields)
  end

  @doc "UI language chosen by the person; nil follows the browser."
  def locale_changeset(user, attrs) do
    user
    |> cast(attrs, [:locale], empty_values: [""])
    |> validate_inclusion(:locale, Overlander.Locales.all())
  end

  @doc """
  Suspend or reactivate. The change is forced so a caller holding a stale
  struct (status already equal to the target) still writes it.
  """
  def status_changeset(user, status) do
    user |> change() |> force_change(:status, status) |> validate_inclusion(:status, @statuses)
  end

  defp validate_name(changeset) do
    changeset
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 80)
  end
end
