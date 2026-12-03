defmodule Overlander.Notifications.Channel do
  @moduledoc """
  Where a person gets notifications: their Pushover user key, the only channel
  so far. Nothing is sent to it until the person types back the code sent to
  it (`confirmed_at`). Only the code's SHA-256 is stored.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "notification_channels" do
    field :address, :string, redact: true
    field :code_hash, :binary, redact: true
    field :code_sent_at, :utc_datetime
    field :code_attempts, :integer, default: 0
    field :confirmed_at, :utc_datetime

    belongs_to :user, Overlander.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc "A new key, unconfirmed, with a fresh code."
  def address_changeset(channel, attrs, code_hash, now) do
    channel
    |> cast(attrs, [:address])
    |> update_change(:address, &(&1 && String.trim(&1)))
    |> validate_required([:address])
    # Pushover user and group keys: 30 letters and digits.
    |> validate_format(:address, ~r/\A[A-Za-z0-9]{30}\z/,
      message: dgettext_noop("errors", "must be the 30 letters and digits of a Pushover user key")
    )
    |> change(code_hash: code_hash, code_sent_at: now, code_attempts: 0, confirmed_at: nil)
  end
end
