defmodule Overlander.Trips.Day do
  @moduledoc "Day N of a trip. Its date comes from the trip's departure (AD-10)."
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.{Leg, Trip}

  @type t :: %__MODULE__{}

  schema "trip_days" do
    field :position, :integer
    field :title, :string
    field :notes, :string

    belongs_to :trip, Trip
    has_many :legs, Leg, preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(day, attrs) do
    day
    |> cast(attrs, [:title, :notes])
    |> validate_length(:title, max: 120)
  end
end
