defmodule Overlander.Trips.Trip do
  @moduledoc """
  A trip: its departure (local date and time at the origin, with the origin's
  time zone) and its state (AD-10, AD-11). Day dates are never stored; they
  follow from the departure date, so moving the departure moves every day.
  The trip's time zone is also every day's, unless a day has its own (ADR 0009).
  A road's information counts for `road_check_days` before the editor asks to
  check it again (#122). Its `holidays` are the calendar a border day's
  expected wait is estimated from, checked on `holidays_checked_on` (#121).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{
    ChecklistItem,
    Contact,
    Day,
    Document,
    Holiday,
    OvernightPlace,
    SplitLimits,
    Traveller
  }

  @type t :: %__MODULE__{}

  @states ~w(planned in_progress finished)

  schema "trips" do
    field :name, :string
    field :departure_date, :date
    field :departure_time, :time
    field :time_zone, :string, default: "America/Sao_Paulo"
    field :state, :string, default: "planned"
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    # A month by default: what was read while planning weeks ahead is asked
    # about again close to the day, and a road checked on the way counts for the rest.
    field :road_check_days, :integer, default: 30
    # When the owner last checked the holiday calendar (#121).
    field :holidays_checked_on, :date

    has_many :days, Day, preload_order: [asc: :position]
    has_many :contacts, Contact, preload_order: [asc: :id]
    has_many :documents, Document, preload_order: [asc: :id]
    has_many :travellers, Traveller, preload_order: [asc: :id]
    has_many :holidays, Holiday, preload_order: [asc: :starts_on, asc: :id]
    # The "before departure" list; the daily lists' ticks are read per day (ADR 0017).
    has_many :checklist_items, ChecklistItem,
      where: [applies_to: "before_departure"],
      preload_order: [asc: :id]

    has_many :overnight_places, OvernightPlace, preload_order: [asc: :position]
    # Nil until the owner saves them: `split_limits/1` gives the defaults.
    embeds_one :split_limits, SplitLimits, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  def states, do: @states

  @doc """
  Name, departure, time zone, how long road information counts and when the
  holiday calendar was checked, as the owner edits them.
  """
  def changeset(trip, attrs) do
    trip
    |> cast(attrs, [
      :name,
      :departure_date,
      :departure_time,
      :time_zone,
      :road_check_days,
      :holidays_checked_on
    ])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> update_change(:time_zone, &String.trim/1)
    |> validate_required([:name, :time_zone, :road_check_days])
    |> validate_length(:name, max: 120)
    |> validate_number(:road_check_days, greater_than_or_equal_to: 1, less_than_or_equal_to: 365)
    |> validate_zone(:time_zone)
  end

  @doc "The owner's limits for the day split (#119), or the defaults until they save some."
  @spec split_limits(t()) :: SplitLimits.t()
  def split_limits(%__MODULE__{split_limits: nil}), do: %SplitLimits{}
  def split_limits(%__MODULE__{split_limits: limits}), do: limits

  @doc "Refuses a `field` that is not a known IANA time zone."
  def validate_zone(changeset, field) do
    validate_change(changeset, field, fn ^field, zone ->
      if match?({:ok, _}, DateTime.now(zone)),
        do: [],
        else: [{field, dgettext_noop("errors", "is not a known IANA time zone")}]
    end)
  end

  @doc """
  The departure instant in UTC, or nil while the date is undecided. A missing
  time means the start of that local day. A local time skipped by a DST change
  resolves to the first valid instant after it; a repeated one to the first.
  """
  @spec departs_at(t()) :: DateTime.t() | nil
  def departs_at(%__MODULE__{departure_date: nil}), do: nil

  def departs_at(%__MODULE__{} = trip),
    do: instant(trip.departure_date, trip.departure_time || ~T[00:00:00], trip.time_zone)

  @doc """
  A local date and time in `zone` as an instant in UTC, or nil for an unknown
  zone. A time skipped by a DST change resolves to the first valid instant
  after it; a repeated one to the first.
  """
  @spec instant(Date.t(), Time.t(), String.t()) :: DateTime.t() | nil
  def instant(date, time, zone) do
    case DateTime.new(date, time, zone) do
      {:ok, dt} -> dt
      {:gap, _before, just_after} -> just_after
      {:ambiguous, first, _second} -> first
      {:error, _} -> nil
    end
    |> then(&(&1 && DateTime.shift_zone!(&1, "Etc/UTC")))
  end

  @doc "Calendar date of day `position` (1-based), or nil while the departure is undecided."
  @spec day_date(t(), pos_integer()) :: Date.t() | nil
  def day_date(%__MODULE__{departure_date: nil}, _position), do: nil
  def day_date(%__MODULE__{departure_date: date}, position), do: Date.add(date, position - 1)
end
