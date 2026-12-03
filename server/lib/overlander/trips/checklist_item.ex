defmodule Overlander.Trips.ChecklistItem do
  @moduledoc """
  A thing to do before departure (#116, ADR 0015): its text, a category (free
  text, e.g. "Documentos") and an optional deadline that counts from one of

    * `"date"`: an exact `date`;
    * `"departure"`: `days_before` the departure;
    * `"day"`: `days_before` the trip day `day_id`.

  A window also sets when it opens, counted the same way: `from_date` or
  `from_days_before`. Relative deadlines are never stored as dates, so moving
  the departure or the days moves them (`due/2`). Removing the day an item
  counts from clears `day_id` (the database does it) and keeps the item;
  removing the item sets `removed_at`, and clearing it restores the item.

  The daily lists (#29, ADR 0017) are not edited: `daily_templates/2` gives a
  day's items, and a row of this table with `applies_to` "every_day" or
  "border_day" is only that item's tick on that day (`day_id`), its `label`
  the template's English text.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Day, Trip}

  @type t :: %__MODULE__{}

  @deadlines ~w(date departure day)
  @max_days 730

  schema "trip_checklist_items" do
    field :label, :string
    field :category, :string
    field :done, :boolean, default: false
    field :deadline, :string
    field :date, :date
    field :from_date, :date
    field :days_before, :integer
    field :from_days_before, :integer
    field :removed_at, :utc_datetime
    field :applies_to, :string, default: "before_departure"

    belongs_to :trip, Trip
    belongs_to :day, Day

    timestamps(type: :utc_datetime)
  end

  @doc """
  Text, category and deadline, as the owner edits them. Only the fields of the
  chosen deadline are kept. Whether `day_id` is a day of the item's trip is
  checked by `Overlander.Trips`.
  """
  def changeset(item, attrs) do
    item
    |> cast(attrs, [
      :label,
      :category,
      :deadline,
      :date,
      :from_date,
      :days_before,
      :from_days_before,
      :day_id
    ])
    |> update_change(:label, &(&1 && String.trim(&1)))
    |> update_change(:category, &(&1 && String.trim(&1)))
    |> validate_required([:label, :category])
    |> validate_length(:label, max: 200)
    |> validate_length(:category, max: 120)
    |> validate_inclusion(:deadline, @deadlines)
    |> validate_deadline()
    # The day or the trip removed meanwhile (another tab): an error, not a crash.
    |> foreign_key_constraint(:day_id)
    |> foreign_key_constraint(:trip_id)
  end

  defp validate_deadline(changeset) do
    case get_field(changeset, :deadline) do
      "date" ->
        changeset
        |> clear([:days_before, :from_days_before, :day_id])
        |> validate_required([:date])
        |> validate_order(:from_date, :date, &(Date.compare(&1, &2) == :gt))

      kind when kind in ["departure", "day"] ->
        changeset
        |> clear([:date, :from_date | if(kind == "departure", do: [:day_id], else: [])])
        |> validate_required(if kind == "day", do: [:days_before, :day_id], else: [:days_before])
        |> validate_number(:days_before,
          greater_than_or_equal_to: 0,
          less_than_or_equal_to: @max_days
        )
        |> validate_number(:from_days_before,
          greater_than_or_equal_to: 0,
          less_than_or_equal_to: @max_days
        )
        # More days before is earlier.
        |> validate_order(:from_days_before, :days_before, &(&1 < &2))

      _none ->
        clear(changeset, [:date, :from_date, :days_before, :from_days_before, :day_id])
    end
  end

  defp clear(changeset, fields), do: Enum.reduce(fields, changeset, &put_change(&2, &1, nil))

  # The window opens no later than the deadline.
  defp validate_order(changeset, from, until, later?) do
    {opens, due} = {get_field(changeset, from), get_field(changeset, until)}

    if opens != nil and due != nil and later?.(opens, due),
      do: add_error(changeset, from, dgettext_noop("errors", "must not be after the deadline")),
      else: changeset
  end

  @doc """
  When the item is due on `trip` (with its days loaded): `{opens, due}` dates
  (`opens` nil unless it is a window), nil without a deadline, `:no_departure`
  for a relative deadline while the departure is undecided, or `:day_removed`
  when the day it counted from is gone.
  """
  @spec due(t(), Trip.t()) :: {Date.t() | nil, Date.t()} | nil | :no_departure | :day_removed
  def due(%__MODULE__{deadline: nil}, _trip), do: nil
  def due(%__MODULE__{deadline: "date"} = item, _trip), do: {item.from_date, item.date}
  def due(%__MODULE__{deadline: "day", day_id: nil}, _trip), do: :day_removed
  def due(%__MODULE__{}, %Trip{departure_date: nil}), do: :no_departure

  def due(%__MODULE__{deadline: "departure"} = item, %Trip{} = trip),
    do: before(trip.departure_date, item)

  def due(%__MODULE__{deadline: "day", day_id: day_id} = item, %Trip{days: days} = trip) do
    case Enum.find(days, &(&1.id == day_id)) do
      nil -> :day_removed
      day -> before(Trip.day_date(trip, day.position), item)
    end
  end

  defp before(date, item) do
    {item.from_days_before && Date.add(date, -item.from_days_before),
     Date.add(date, -item.days_before)}
  end

  # Every day's items, then a border day's. Labels and categories are English
  # msgids, stored as they are and translated when shown. An item with
  # `measure` ticks itself when the latest fresh reading of `source` has
  # `field` at `min` or more (`Overlander.Trips.daily_checklist/4`).
  # shortcut: minimums guessed without the real car, power station and phone, revisit on the road (#180)
  @every_day [
    %{
      label: gettext_noop("Tank at least half full"),
      category: gettext_noop("Car"),
      measure: {"obd", "fuel_pct", 50}
    },
    %{
      label: gettext_noop("Power station at least 80% charged"),
      category: gettext_noop("Power"),
      measure: {"bluetti", "soc_pct", 80}
    },
    %{
      label: gettext_noop("Phone at least 80% charged"),
      category: gettext_noop("Phone"),
      measure: {"iphone", "battery_pct", 80}
    },
    %{label: gettext_noop("Tyres, lights and fluids looked at"), category: gettext_noop("Car")},
    %{label: gettext_noop("Water and snacks in the car"), category: gettext_noop("Supplies")},
    %{label: gettext_noop("Today's route and stay read through"), category: gettext_noop("Plan")},
    %{label: gettext_noop("Nothing left behind where we slept"), category: gettext_noop("Plan")}
  ]

  @pet %{label: gettext_noop("Pet's water, food and lead at hand"), category: gettext_noop("Pet")}

  @border_day [
    %{
      label: gettext_noop("Documents the border requires at hand"),
      category: gettext_noop("Documents")
    },
    %{
      label: gettext_noop("Car insurance valid in the next country"),
      category: gettext_noop("Documents")
    },
    %{
      label: gettext_noop("Food that may not cross used up or put aside to declare"),
      category: gettext_noop("Border")
    },
    %{
      label: gettext_noop("Cash or card for the next country's tolls"),
      category: gettext_noop("Money")
    }
  ]

  @doc """
  A day's checklist (#29): every day's items (the pet's only when the trip
  lists a pet), then a border day's. Each is `%{applies_to, label, category,
  measure}`, `measure` nil unless the item ticks itself. Takes the trip with
  its travellers loaded.
  """
  @spec daily_templates(Trip.t(), Day.t()) :: [map()]
  def daily_templates(%Trip{travellers: travellers}, %Day{is_border_day: border?}) do
    pet = if Enum.any?(travellers, &(&1.type == "pet")), do: [@pet], else: []
    border = if border?, do: @border_day, else: []

    Enum.map(@every_day ++ pet, &Map.merge(%{applies_to: "every_day", measure: nil}, &1)) ++
      Enum.map(border, &Map.merge(%{applies_to: "border_day", measure: nil}, &1))
  end
end
