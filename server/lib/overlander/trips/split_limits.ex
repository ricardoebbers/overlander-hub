defmodule Overlander.Trips.SplitLimits do
  @moduledoc """
  The owner's limits for splitting a trip into days (#119), kept on the trip:
  the most driving a day may have, the break time each driving day adds, the
  daylight that must be left on arrival (before sunset), when driving starts
  (a fixed local time, sunrise or dawn at the day's first place) and whether
  only places with a stay nearby may be overnight stops. All durations in
  minutes.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @starts ~w(time sunrise dawn)

  @type t :: %__MODULE__{}

  @primary_key false
  embedded_schema do
    field :max_drive_minutes, Overlander.Minutes, default: 480
    field :break_minutes, Overlander.Minutes, default: 60
    field :daylight_minutes, Overlander.Minutes, default: 60
    field :start, :string, default: "time"
    field :start_time, :time, default: ~T[08:00:00]
    field :stay_nearby, :boolean, default: false
  end

  def starts, do: @starts

  @doc false
  def changeset(limits, attrs) do
    limits
    |> cast(attrs, [
      :max_drive_minutes,
      :break_minutes,
      :daylight_minutes,
      :start,
      :start_time,
      :stay_nearby
    ])
    |> validate_required([:max_drive_minutes, :break_minutes, :daylight_minutes, :start])
    |> validate_number(:max_drive_minutes, greater_than: 0, less_than_or_equal_to: 1440)
    |> validate_number(:break_minutes, greater_than_or_equal_to: 0, less_than_or_equal_to: 1440)
    |> validate_number(:daylight_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1440
    )
    |> validate_inclusion(:start, @starts)
    |> then(fn changeset ->
      if get_field(changeset, :start) == "time",
        do: validate_required(changeset, [:start_time]),
        else: changeset
    end)
  end
end
