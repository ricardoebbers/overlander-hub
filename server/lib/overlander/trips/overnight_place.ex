defmodule Overlander.Trips.OvernightPlace do
  @moduledoc """
  A place where the car could stop for the night (#119), in the trip's order,
  from which the editor proposes a split into days (`Overlander.Trips.DaySplit`).
  `must_stop` makes it an overnight stop in every proposal. Coordinates are
  entered as "lat, lon", with the same map and search as a stop.

  Like a leg's road (`Overlander.Trips.Leg`), `route`, `route_metres` and
  `route_seconds` are the road from the place before it, as OSRM found it
  (`Overlander.Trips.RouteLeg`) for the points `route_key` names; `drive/2`
  gives them only while those are still the two places.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{RoadRoute, Stop, Trip}

  @type t :: %__MODULE__{}

  schema "trip_overnight_places" do
    field :position, :integer
    field :name, :string
    field :lat, :float
    field :lon, :float
    field :must_stop, :boolean, default: false
    field :route, {:array, {:array, :float}}
    field :route_key, :string
    field :route_metres, :integer
    field :route_seconds, :integer
    field :coordinates, :string, virtual: true
    # A planned trip's town (#210), not stored: the drive from the road into
    # it and back as `{metres, seconds}`, which its road and the next place's
    # include and a day passing through it does not drive (`DaySplit`).
    field :detour, :any, virtual: true

    belongs_to :trip, Trip

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(place, attrs) do
    place
    |> cast(attrs, [:name, :coordinates, :must_stop])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: 120)
    |> Stop.put_coordinates()
    |> validate_required([:lat, :lon],
      message: dgettext_noop("errors", "enter coordinates as \"lat, lon\"")
    )
  end

  @doc """
  The road from `previous` to `place`: `{metres, seconds}`, `:no_road` when
  OSRM found none, or `:unknown` while it is not known for these two places.
  Never a straight-line guess.
  """
  @spec drive(t(), t()) :: {non_neg_integer(), non_neg_integer()} | :no_road | :unknown
  def drive(%__MODULE__{} = previous, %__MODULE__{} = place) do
    cond do
      place.route_key != RoadRoute.key([previous, place]) -> :unknown
      place.route == nil -> :no_road
      place.route_metres == nil -> :unknown
      true -> {place.route_metres, place.route_seconds}
    end
  end
end
