defmodule Overlander.Trips.Leg do
  @moduledoc "A stretch of road within a day."
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.{Day, Stop}

  @type t :: %__MODULE__{}

  schema "trip_legs" do
    field :position, :integer
    field :name, :string
    field :notes, :string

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
end
