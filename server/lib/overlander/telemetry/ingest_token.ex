defmodule Overlander.Telemetry.IngestToken do
  @moduledoc """
  A revocable credential that lets one device post telemetry over HTTP (SG-04).

  Only the SHA-256 of the token is stored. Every reading sent with a token gets
  the token's `device` and `stream`, so the sender cannot claim to be another
  device. See `Overlander.Telemetry.IngestTokens` for creating and checking tokens.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  # Same patterns as `device` and `stream` in contracts/message.schema.json.
  @device_format ~r/^[a-z0-9][a-z0-9_-]{1,31}$/
  @stream_format ~r/^[a-z0-9]{8,32}$/

  schema "ingest_tokens" do
    field :name, :string
    field :device, :string
    field :stream, :string
    field :token_hash, :binary, redact: true
    field :last_used_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Changeset for a new token; `stream` and `token_hash` are set by the caller."
  def create_changeset(token, attrs) do
    token
    |> cast(attrs, [:name, :device, :stream, :token_hash])
    |> validate_required([:name, :device, :stream, :token_hash])
    |> update_change(:name, &String.trim/1)
    |> validate_length(:name, min: 1, max: 100)
    |> validate_format(:device, @device_format,
      message: "must be lowercase letters, digits, _ or -, 2 to 32 characters"
    )
    |> validate_format(:stream, @stream_format)
    |> unique_constraint(:token_hash)
    |> unique_constraint(:stream)
  end
end
