defmodule Overlander.Accounts.Passkey do
  @moduledoc "A WebAuthn credential registered by a user. The public key is stored as CBOR."
  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "user_passkeys" do
    field :credential_id, :binary
    field :cose_key, :binary
    field :sign_count, :integer, default: 0
    field :aaguid, :binary
    field :label, :string
    field :last_used_at, :utc_datetime

    belongs_to :user, Overlander.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(passkey, attrs) do
    passkey
    |> cast(attrs, [:credential_id, :cose_key, :sign_count, :aaguid, :label])
    |> validate_required([:credential_id, :cose_key, :label])
    |> validate_length(:label, max: 80)
    |> unique_constraint(:credential_id)
  end

  @doc "Decoded COSE key, as Wax expects it."
  @spec cose_key_map(t()) :: map()
  def cose_key_map(%__MODULE__{cose_key: bin}) do
    {:ok, key, ""} = CBOR.decode(bin)

    # CBOR byte strings come back wrapped in a tag; Wax wants bare binaries.
    Map.new(key, fn
      {k, %CBOR.Tag{tag: :bytes, value: v}} -> {k, v}
      pair -> pair
    end)
  end

  @doc "CBOR encoding of a COSE key map coming from Wax."
  @spec encode_cose_key(map()) :: binary()
  def encode_cose_key(key) do
    key
    |> Map.new(fn
      {k, v} when is_binary(v) -> {k, %CBOR.Tag{tag: :bytes, value: v}}
      pair -> pair
    end)
    |> CBOR.encode()
  end
end
