defmodule Overlander.Trips.Trip do
  @moduledoc """
  A trip: its departure (local date and time at the origin, with the origin's
  time zone) and its state (AD-10, AD-11). Day dates are never stored; they
  follow from the departure date, so moving the departure moves every day.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Contact, Day, Document}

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

    has_many :days, Day, preload_order: [asc: :position]
    has_many :contacts, Contact, preload_order: [asc: :id]
    has_many :documents, Document, preload_order: [asc: :id]

    timestamps(type: :utc_datetime)
  end

  def states, do: @states

  @doc "Name, departure and time zone, as the owner edits them."
  def changeset(trip, attrs) do
    trip
    |> cast(attrs, [:name, :departure_date, :departure_time, :time_zone])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> update_change(:time_zone, &String.trim/1)
    |> validate_required([:name, :time_zone])
    |> validate_length(:name, max: 120)
    |> validate_change(:time_zone, fn :time_zone, zone ->
      if known_zone?(zone),
        do: [],
        else: [time_zone: dgettext_noop("errors", "is not a known IANA time zone")]
    end)
  end

  @doc """
  The departure instant in UTC, or nil while the date is undecided. A missing
  time means the start of that local day. A local time skipped by a DST change
  resolves to the first valid instant after it; a repeated one to the first.
  """
  @spec departs_at(t()) :: DateTime.t() | nil
  def departs_at(%__MODULE__{departure_date: nil}), do: nil

  def departs_at(%__MODULE__{} = trip) do
    local_time = trip.departure_time || ~T[00:00:00]

    case DateTime.new(trip.departure_date, local_time, trip.time_zone) do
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

  defp known_zone?(zone) do
    match?({:ok, _}, DateTime.now(zone))
  end
end
