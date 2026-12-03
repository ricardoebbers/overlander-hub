defmodule Overlander.Trips.Traveller do
  @moduledoc """
  Someone or something on the trip whose documents a border day checks: a
  person, the pet or the car (the same list as `Document.owners/0`), by name.
  A document is theirs when its holder is of the same type and its holder's
  name is theirs, or it has no holder's name and they are the only one of
  their type on the trip (ADR 0012).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Document, Trip}

  @type t :: %__MODULE__{}

  schema "trip_travellers" do
    field :type, :string
    field :name, :string

    belongs_to :trip, Trip

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(traveller, attrs) do
    traveller
    |> cast(attrs, [:type, :name])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:type, :name])
    |> validate_inclusion(:type, Document.owners())
    |> validate_length(:name, max: 120)
    # Type and name are how a document finds its holder, so they must not repeat.
    |> unique_constraint([:trip_id, :type, :name],
      error_key: :name,
      message: dgettext_noop("errors", "is already on the list")
    )
  end
end
