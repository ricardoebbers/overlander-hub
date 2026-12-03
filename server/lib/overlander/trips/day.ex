defmodule Overlander.Trips.Day do
  @moduledoc """
  Day N of a trip. Its date comes from the trip's departure (AD-10). A border
  day is one that crosses into another country, and only a border day holds
  `requirements` (the document kinds it needs); the stay that starts on a day
  is its `lodging`. On a day with legs, `drive_start` and `drive_end` say when
  the car is expected to be driving, as local times in the trip's time zone;
  a blank one means the start or the end of the day.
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

    belongs_to :trip, Trip
    has_many :legs, Leg, preload_order: [asc: :position]
    has_one :lodging, Lodging
    has_many :requirements, Requirement, preload_order: [asc: :id]

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(day, attrs) do
    day
    |> cast(attrs, [:title, :notes, :is_border_day, :drive_start, :drive_end])
    |> validate_length(:title, max: 120)
    |> validate_driving_hours()
  end

  # Driving that goes on past midnight is not planned for: the end comes after the start.
  defp validate_driving_hours(changeset) do
    start = get_field(changeset, :drive_start)
    finish = get_field(changeset, :drive_end)

    if start && finish && Time.compare(finish, start) != :gt,
      do: add_error(changeset, :drive_end, dgettext_noop("errors", "must be after the start")),
      else: changeset
  end
end
