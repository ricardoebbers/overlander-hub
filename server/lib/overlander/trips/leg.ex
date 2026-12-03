defmodule Overlander.Trips.Leg do
  @moduledoc """
  A stretch of road within a day. `route` is the road between its stops as
  OSRM found it (`Overlander.Trips.RouteLeg`), `route_metres` and
  `route_seconds` its distance and driving time from the same reply, all for
  the stops `route_key` names; `road/1` and `drive/1` give them only while the
  stops are still those.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.{Day, RoadRoute, Stop}

  @type t :: %__MODULE__{}

  schema "trip_legs" do
    field :position, :integer
    field :name, :string
    field :notes, :string
    field :route, {:array, {:array, :float}}
    field :route_key, :string
    field :route_metres, :integer
    field :route_seconds, :integer

    belongs_to :day, Day
    has_many :stops, Stop, preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(leg, attrs) do
    leg
    |> cast(attrs, [:name, :notes])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: 120)
  end

  @doc """
  The road between the leg's stops (preloaded), as `[lat, lon]` pairs, or nil
  while it is not known for the stops the leg has now: the map then joins
  them with straight lines.
  """
  @spec road(t()) :: [[float()]] | nil
  def road(%__MODULE__{route: [_ | _] = route, route_key: key, stops: stops}) do
    if key == RoadRoute.key(stops), do: route
  end

  def road(%__MODULE__{}), do: nil

  @doc """
  The road distance (metres) and driving time (seconds) between the leg's
  stops (preloaded): `{metres, seconds}`, `:no_road` when OSRM found no road
  for them, `:unknown` while not known for the stops the leg has now, or nil
  for fewer than two stops. Never a straight-line guess.
  """
  @spec drive(t()) :: {non_neg_integer(), non_neg_integer()} | :no_road | :unknown | nil
  def drive(%__MODULE__{stops: stops} = leg) do
    case RoadRoute.key(stops) do
      nil -> nil
      key when key != leg.route_key -> :unknown
      _key when leg.route == nil -> :no_road
      _key when leg.route_metres == nil -> :unknown
      _key -> {leg.route_metres, leg.route_seconds}
    end
  end
end
