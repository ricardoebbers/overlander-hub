defmodule Overlander.Notifications.Delivery do
  @moduledoc """
  Delivery log: one alert (`kind` "alert", with its `severity`), or one trip
  starting or ending (`kind` "trip_started" or "trip_finished", #144),
  notified to one person. `queued` until it is sent (`sent`), given up on
  (`failed`, with Pushover's, Telegram's or the network's `error`), or dropped
  before it went out (`cancelled`, see `Overlander.Notifications.Deliver`).
  """
  use Ecto.Schema

  alias Overlander.Accounts.User
  alias Overlander.Alerts.Alert
  alias Overlander.Notifications.Channel
  alias Overlander.Trips.Trip

  @type t :: %__MODULE__{}

  schema "notification_deliveries" do
    field :kind, :string, default: "alert"
    field :severity, :string
    field :status, :string, default: "queued"
    field :error, :string
    field :sent_at, :utc_datetime

    belongs_to :user, User
    belongs_to :alert, Alert
    belongs_to :trip, Trip
    belongs_to :channel, Channel

    timestamps(type: :utc_datetime)
  end
end
