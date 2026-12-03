defmodule Overlander.Trips.Document do
  @moduledoc """
  A paper the trip carries: its kind (free text, e.g. "Passaporte"),
  whom it is for (`owner`: a person, the pet or the car, and `owner_name`
  when there is more than one), its last valid day and where the paper copy
  is kept. A border day's `Requirement` names a kind with the same text.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Overlander.Trips.Trip

  @type t :: %__MODULE__{}

  # Same list as contracts/trip.schema.json.
  @owners ~w(person pet car)

  schema "trip_documents" do
    field :owner, :string
    field :owner_name, :string
    field :kind, :string
    field :valid_until, :date
    field :physical_location, :string

    belongs_to :trip, Trip

    timestamps(type: :utc_datetime)
  end

  def owners, do: @owners

  @doc false
  def changeset(document, attrs) do
    document
    |> cast(attrs, [:owner, :owner_name, :kind, :valid_until, :physical_location])
    # A cleared field is cast to nil; String.trim/1 alone would crash on it.
    |> update_change(:kind, &(&1 && String.trim(&1)))
    |> update_change(:owner_name, &(&1 && String.trim(&1)))
    |> validate_required([:owner, :kind])
    |> validate_inclusion(:owner, @owners)
    |> validate_length(:kind, max: 120)
    |> validate_length(:owner_name, max: 120)
    |> validate_length(:physical_location, max: 200)
  end
end
