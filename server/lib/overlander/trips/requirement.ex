defmodule Overlander.Trips.Requirement do
  @moduledoc """
  A document kind a border day requires. It is met when the trip has
  a document whose `kind` is the same text, every listed traveller of a holder
  type those documents have holds one, and none of that kind expires before
  the day (`Overlander.Trips.uncovered_requirements/1`).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.Day

  @type t :: %__MODULE__{}

  schema "trip_requirements" do
    field :document_kind, :string

    belongs_to :day, Day

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(requirement, attrs) do
    requirement
    |> cast(attrs, [:document_kind])
    |> update_change(:document_kind, &(&1 && String.trim(&1)))
    |> validate_required([:document_kind])
    |> validate_length(:document_kind, max: 120)
    |> unique_constraint([:day_id, :document_kind],
      error_key: :document_kind,
      message: dgettext_noop("errors", "this day already requires it")
    )
  end
end
