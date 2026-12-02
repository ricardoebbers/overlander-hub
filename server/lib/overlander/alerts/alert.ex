defmodule Overlander.Alerts.Alert do
  @moduledoc """
  An alert raised by a rule. It stays open until someone presses "Resolved";
  "I'm fine" (`acknowledged_at`) keeps it open but quiet until it gets worse
  (AL-03). `last_raised_at` is when it was last raised, for the 30-minute
  no-repeat window (AL-02).
  """
  use Ecto.Schema

  alias Overlander.Alerts.Rule

  @type t :: %__MODULE__{}

  schema "alerts" do
    field :severity, :string
    field :value, :float
    field :raised_at, :utc_datetime_usec
    field :last_raised_at, :utc_datetime_usec
    field :acknowledged_at, :utc_datetime
    field :resolved_at, :utc_datetime

    belongs_to :rule, Rule

    timestamps(type: :utc_datetime)
  end
end
