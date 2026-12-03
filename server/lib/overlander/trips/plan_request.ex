defmodule Overlander.Trips.PlanRequest do
  @moduledoc """
  What the owner asks the planner for (#203), as the plan form checks it: the
  new trip's name, departure and time zone (as on the trip form), the limits
  of the day split (`Overlander.Trips.SplitLimits`; no stay nearby, since a
  planned trip has no stays yet) and the "where to sleep" rule, the fewest
  lodgings a town needs to be a night's candidate. The origin, the via points
  and the destination are named places checked as overnight places are
  (`Overlander.Trips.OvernightPlace.changeset/2`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.{SplitLimits, Trip}

  @type t :: %__MODULE__{}

  @primary_key false
  embedded_schema do
    field :name, :string
    field :departure_date, :date
    field :departure_time, :time
    field :time_zone, :string, default: "America/Sao_Paulo"
    field :min_lodgings, :integer, default: 3
    embeds_one :limits, SplitLimits, on_replace: :update
  end

  @doc false
  def changeset(request, attrs) do
    request
    |> cast(attrs, [:name, :departure_date, :departure_time, :time_zone, :min_lodgings])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> update_change(:time_zone, &String.trim/1)
    |> validate_required([:name, :departure_date, :time_zone, :min_lodgings])
    |> validate_length(:name, max: 120)
    |> validate_number(:min_lodgings, greater_than_or_equal_to: 1, less_than_or_equal_to: 100)
    |> Trip.validate_zone(:time_zone)
    |> cast_embed(:limits, required: true, with: &limits_changeset/2)
  end

  defp limits_changeset(limits, attrs),
    do: limits |> SplitLimits.changeset(attrs) |> put_change(:stay_nearby, false)

  @doc "A new request, with the split's default limits."
  @spec new() :: t()
  def new, do: %__MODULE__{limits: %SplitLimits{}}
end
