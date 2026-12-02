defmodule Overlander.Trips.Day do
  @moduledoc """
  Day N of a trip. Its date comes from the trip's departure (AD-10). A border
  day is one that crosses into another country; the stay that starts on it is
  its `lodging`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.{Leg, Lodging, Trip}

  @type t :: %__MODULE__{}

  schema "trip_days" do
    field :position, :integer
    field :title, :string
    field :notes, :string
    field :is_border_day, :boolean, default: false

    belongs_to :trip, Trip
    has_many :legs, Leg, preload_order: [asc: :position]
    has_one :lodging, Lodging

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(day, attrs) do
    day
    |> cast(attrs, [:title, :notes, :is_border_day])
    |> validate_length(:title, max: 120)
  end
end
