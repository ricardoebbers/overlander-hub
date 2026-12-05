defmodule Overlander.Notifications.Channel do
  @moduledoc """
  Where a person gets notifications, at most one channel of each kind: a
  Pushover user key (`kind` "pushover"), confirmed when the person types back
  the code sent to it, and a Telegram chat (`kind` "telegram", #89), linked
  when the person sends the bot the code shown on `/account`; the chat id is
  only known then. Nothing is sent before `confirmed_at`. Only the code's
  SHA-256 is stored and, for Pushover, those of the codes new sends replaced
  (`replaced_code_hashes`, newest first; two tabs, #195, or several sends,
  #206): typed, each is answered as replaced, not wrong. A Telegram page
  holds its own code, so Telegram keeps none.

  A person's confirmed channels are in the order they choose: by `position`,
  then in the order they were confirmed (#88). Messages go to the first; a
  critical alert falls back to the next (`Overlander.Notifications.escalate/3`).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "notification_channels" do
    field :kind, :string, default: "pushover"
    field :address, :string, redact: true
    field :code_hash, :binary, redact: true
    field :replaced_code_hashes, {:array, :binary}, default: [], redact: true
    field :code_sent_at, :utc_datetime
    field :code_attempts, :integer, default: 0
    field :confirmed_at, :utc_datetime
    field :position, :integer, default: 0

    belongs_to :user, Overlander.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc "The product's name for a `kind`, as shown on screen (not translated)."
  def kind_name("telegram"), do: "Telegram"
  def kind_name(_pushover), do: "Pushover"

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
    |> change(
      kind: "pushover",
      code_hash: code_hash,
      code_sent_at: now,
      code_attempts: 0,
      confirmed_at: nil
    )
  end

  @doc "A Telegram link waiting for the code to reach the bot; no chat yet."
  def telegram_changeset(channel, code_hash, now) do
    change(channel,
      kind: "telegram",
      address: nil,
      code_hash: code_hash,
      code_sent_at: now,
      code_attempts: 0,
      confirmed_at: nil
    )
  end
end
