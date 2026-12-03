defmodule Overlander.Notifications.Delivery do
  @moduledoc """
  Delivery log: one alert notified to one person. `queued` until it is sent
  (`sent`), given up on (`failed`, with Pushover's or the network's `error`),
  or dropped because the alert was answered or the channel removed before it
  went out (`cancelled`).
  """
  use Ecto.Schema

  alias Overlander.Accounts.User
  alias Overlander.Alerts.Alert
  alias Overlander.Notifications.Channel

  @type t :: %__MODULE__{}

  schema "notification_deliveries" do
    field :severity, :string
    field :status, :string, default: "queued"
    field :error, :string
    field :sent_at, :utc_datetime

    belongs_to :user, User
    belongs_to :alert, Alert
    belongs_to :channel, Channel

    timestamps(type: :utc_datetime)
  end
end
