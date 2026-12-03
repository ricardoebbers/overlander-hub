defmodule Overlander.Trips.Contact do
  @moduledoc "Someone to call during the trip: insurer, vet, consulate, garage (AD-08)."
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.Trip

  @type t :: %__MODULE__{}

  # Same list as contracts/trip.schema.json.
  @categories ~w(insurer vet consulate garage emergency other)

  schema "trip_contacts" do
    field :name, :string
    field :category, :string
    field :country, :string
    field :city, :string
    field :phone, :string
    field :notes, :string

    belongs_to :trip, Trip

    timestamps(type: :utc_datetime)
  end

  def categories, do: @categories

  @doc false
  def changeset(contact, attrs) do
    contact
    |> cast(attrs, [:name, :category, :country, :city, :phone, :notes])
    # A cleared field is cast to nil; String.trim/1 alone would crash on it.
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :category])
    |> validate_length(:name, max: 120)
    |> validate_length(:country, max: 120)
    |> validate_length(:city, max: 120)
    |> validate_inclusion(:category, @categories)
    |> validate_phone()
  end

  @doc "Phone numbers become tel: links: digits, spaces and + ( ) - . only."
  def validate_phone(changeset) do
    changeset
    |> update_change(:phone, &(&1 && String.trim(&1)))
    |> validate_format(:phone, ~r/^\+?[0-9 ().-]{3,30}$/,
      message: dgettext_noop("errors", "use digits, spaces and + ( ) - . only")
    )
  end
end
