defmodule Overlander.Trips.Day do
  @moduledoc """
  Day N of a trip. Its date comes from the trip's departure (AD-10). A border
  day is one that crosses into another country, and only a border day holds
  `requirements` (the document kinds it needs); the stay that starts on a day
  is its `lodging`. On a day with legs, `drive_start` and `drive_end` say when
  the car is expected to be driving; a blank one means the start or the end
  of the day.

  A day starts in its `time_zone` (blank: the trip's) and ends in its
  `end_time_zone` (blank: the one it starts in), so a day that crosses into
  another zone sets the second (ADR 0009). Its date and `drive_start` are local
  to the zone it starts in; `drive_end` and the check-in of the stay that
  starts on it, to the zone it ends in.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Leg, Lodging, Requirement, Trip}

  @type t :: %__MODULE__{}

  schema "trip_days" do
    field :position, :integer
    field :title, :string
    field :notes, :string
    field :is_border_day, :boolean, default: false
    field :drive_start, :time
    field :drive_end, :time
    field :time_zone, :string
    field :end_time_zone, :string

    belongs_to :trip, Trip
    has_many :legs, Leg, preload_order: [asc: :position]
    has_one :lodging, Lodging
    has_many :requirements, Requirement, preload_order: [asc: :id]

    timestamps(type: :utc_datetime)
  end

  @doc "Fields as the owner edits them; `validate_driving_hours/2` needs the trip."
  def changeset(day, attrs) do
    day
    |> cast(attrs, [
      :title,
      :notes,
      :is_border_day,
      :drive_start,
      :drive_end,
      :time_zone,
      :end_time_zone
    ])
    |> update_change(:time_zone, &(&1 && String.trim(&1)))
    |> update_change(:end_time_zone, &(&1 && String.trim(&1)))
    |> validate_length(:title, max: 120)
    |> Trip.validate_zone(:time_zone)
    |> Trip.validate_zone(:end_time_zone)
  end

  @doc """
  Driving that goes on past midnight is not planned for: the end comes after
  the start. In one zone that compares wall-clock times; on a day that
  crosses zones, the instants on the day's date.
  """
  def validate_driving_hours(changeset, %Trip{} = trip) do
    day = apply_changes(changeset)

    if day.drive_start && day.drive_end && !ends_after_start?(day, trip),
      do: add_error(changeset, :drive_end, dgettext_noop("errors", "must be after the start")),
      else: changeset
  end

  defp ends_after_start?(day, trip) do
    case zones(day, trip) do
      {zone, zone} ->
        Time.compare(day.drive_end, day.drive_start) == :gt

      {from, to} ->
        # shortcut: an undecided departure compares the zones' offsets of today, so a
        # DST change by the trip's date can move the limit by an hour; revisit with #135
        date = (day.position && Trip.day_date(trip, day.position)) || Date.utc_today()

        with %DateTime{} = start <- Trip.instant(date, day.drive_start, from),
             %DateTime{} = finish <- Trip.instant(date, day.drive_end, to) do
          DateTime.compare(finish, start) == :gt
        else
          # An unknown zone is refused on its own field.
          nil -> true
        end
    end
  end

  @doc "The zones the day starts and ends in: `{start, end}`, the same one unless it crosses."
  @spec zones(t(), Trip.t()) :: {String.t(), String.t()}
  def zones(%__MODULE__{} = day, %Trip{time_zone: trip_zone}) do
    start = day.time_zone || trip_zone
    {start, day.end_time_zone || start}
  end
end
