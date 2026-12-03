defmodule Overlander.Trips.Leg do
  @moduledoc """
  A stretch of road within a day. `route` is the road between its stops as
  OSRM found it (`Overlander.Trips.RouteLeg`), for the stops `route_key`
  names; `road/1` gives it only while the stops are still those.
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
end
