defmodule Overlander.Notifications.Delivery do
  @moduledoc """
  Delivery log: one alert (`kind` "alert", with its `severity`), or one trip
  starting or ending (`kind` "trip_started" or "trip_finished", #144),
  notified to one person on one channel. `queued` until it is sent (`sent`),
  refused by Pushover or Telegram (`refused`, with their `error`), given up on
  after the retries (`failed`, with the last `error`), or dropped before it
  went out (`cancelled`, see `Overlander.Notifications.Deliver`).

  A critical alert sent on to the person's next channel (#88) names the
  raise's first delivery (`escalated_from`) and says why in `escalation`:
  "undelivered" (the channel before refused it, gave up or was removed) or
  "unanswered" (it was delivered and nobody answered it in time).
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
    field :escalation, :string

    belongs_to :user, User
    belongs_to :alert, Alert
    belongs_to :trip, Trip
    belongs_to :channel, Channel
    belongs_to :escalated_from, __MODULE__

    timestamps(type: :utc_datetime)
  end
end
