defmodule Overlander.Trips.Supermarket do
  @moduledoc """
  A supermarket near a stay candidate, as the owner entered it: its place
  ("lat, lon", for the walking-directions link) and how far it is on foot.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.Stop

  @type t :: %__MODULE__{}

  embedded_schema do
    field :name, :string
    field :lat, :float
    field :lon, :float
    field :walk_m, :integer
    field :coordinates, :string, virtual: true
  end

  @doc false
  def changeset(supermarket, attrs) do
    supermarket
    |> cast(attrs, [:name, :coordinates, :walk_m])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :coordinates])
    |> validate_length(:name, max: 120)
    |> validate_number(:walk_m, greater_than_or_equal_to: 0, less_than: 100_000)
    |> Stop.put_coordinates()
  end
end
