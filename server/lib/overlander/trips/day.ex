defmodule Overlander.Trips.Day do
  @moduledoc """
  Day N of a trip. Its date comes from the trip's departure (AD-10). A border
  day is one that crosses into another country, and only a border day holds
  `requirements` (the document kinds it needs); the stay that starts on a day
  is its `lodging`, the roads it uses its `roads` (#122), and the places
  compared for it its `stay_candidates` (#120). A border day may name the
  countries it leaves and enters, whose holidays its expected wait counts
  (`Overlander.Trips.BorderWait`, #121). On a day with legs,
  `drive_start` and `drive_end` say when the car is expected to be driving;
  a blank one means the start or the end of the day.

  A day starts in its `time_zone` (blank: the trip's) and ends in its
  `end_time_zone` (blank: the one it starts in), so a day that crosses into
  another zone sets the second (ADR 0009). Its date and `drive_start` are local
  to the zone it starts in; `drive_end` and the check-in of the stay that
  starts on it, to the zone it ends in.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Leg, Lodging, Requirement, Road, StayCandidate, Trip}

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
    # As the owner names them on a border day, for its expected wait (#121).
    # shortcut: free text matched exactly against the holiday calendar, revisit when days know their country (#126)
    field :leaving_country, :string
    field :entering_country, :string

    belongs_to :trip, Trip
    has_many :legs, Leg, preload_order: [asc: :position]
    has_one :lodging, Lodging
    has_many :requirements, Requirement, preload_order: [asc: :id]
    has_many :roads, Road, preload_order: [asc: :position]
    has_many :stay_candidates, StayCandidate, preload_order: [desc: :favourite, asc: :id]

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
      :end_time_zone,
      :leaving_country,
      :entering_country
    ])
    |> update_change(:time_zone, &(&1 && String.trim(&1)))
    |> update_change(:end_time_zone, &(&1 && String.trim(&1)))
    |> update_change(:leaving_country, &(&1 && String.trim(&1)))
    |> update_change(:entering_country, &(&1 && String.trim(&1)))
    |> validate_length(:title, max: 120)
    |> validate_length(:leaving_country, max: 120)
    |> validate_length(:entering_country, max: 120)
    |> Trip.validate_zone(:time_zone)
    |> Trip.validate_zone(:end_time_zone)
  end

  @doc """
  Driving that goes on past midnight is not planned for: the end comes after
  the start. In one zone that compares wall-clock times; on a day that
  crosses zones, the instants on the day's date.
  """
  def validate_driving_hours(changeset, %Trip{} = trip) do
    if ends_before_start?(apply_changes(changeset), trip),
      do: add_error(changeset, :drive_end, dgettext_noop("errors", "must be after the start")),
      else: changeset
  end

  @doc """
  Whether both driving hours are set and the end does not come after the
  start, as `validate_driving_hours/2` checks. Saving refuses that, but on a
  day that crosses zones a departure set or moved afterwards (a DST change by
  the new date) or a moved day can still bring it about, so the editor shows
  it (#135).
  """
  @spec ends_before_start?(t(), Trip.t()) :: boolean()
  def ends_before_start?(%__MODULE__{} = day, %Trip{} = trip) do
    # An unknown zone is refused on its own field.
    day.drive_start != nil and day.drive_end != nil and
      case driving_seconds(day, trip) do
        nil -> false
        seconds -> seconds <= 0
      end
  end

  @doc """
  How long the day's driving hours last, in seconds: from `drive_start` (blank:
  the start of the day) to `drive_end` (blank: its end). In one zone that is
  wall-clock time; on a day that crosses zones, the time between the instants
  on the day's date. Nil for an unknown zone.
  """
  @spec driving_seconds(t(), Trip.t()) :: integer() | nil
  def driving_seconds(%__MODULE__{} = day, %Trip{} = trip) do
    case zones(day, trip) do
      {zone, zone} ->
        clock_seconds(day.drive_end, 86_400) - clock_seconds(day.drive_start, 0)

      {from, to} ->
        # shortcut: an undecided departure compares the zones' offsets of today, so a
        # DST change by the trip's date can move the limit by an hour; once the departure
        # is set, the editor flags a day this turns around (ends_before_start?/2, #135)
        date = (day.position && Trip.day_date(trip, day.position)) || Date.utc_today()

        finish =
          if day.drive_end,
            do: Trip.instant(date, day.drive_end, to),
            else: Trip.instant(Date.add(date, 1), ~T[00:00:00], to)

        with %DateTime{} = start <- Trip.instant(date, day.drive_start || ~T[00:00:00], from),
             %DateTime{} <- finish do
          DateTime.diff(finish, start)
        end
    end
  end

  defp clock_seconds(nil, blank), do: blank
  defp clock_seconds(time, _blank), do: Time.diff(time, ~T[00:00:00])

  @doc "The zones the day starts and ends in: `{start, end}`, the same one unless it crosses."
  @spec zones(t(), Trip.t()) :: {String.t(), String.t()}
  def zones(%__MODULE__{} = day, %Trip{time_zone: trip_zone}) do
    start = day.time_zone || trip_zone
    {start, day.end_time_zone || start}
  end
end
