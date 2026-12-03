defmodule Overlander.Trips.Contact do
  @moduledoc """
  Someone to call during the trip: insurer, vet, pet shop, consulate, garage,
  hospital (AD-08). It may have a place, entered as "lat, lon" with the same map and
  search as a stop, so the nearest help can be found on the road
  (`Overlander.Trips.nearest_help/3`).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Stop, Trip}

  @type t :: %__MODULE__{}

  # Same list as contracts/trip.schema.json.
  @categories ~w(insurer vet pet_shop consulate garage hospital charger emergency other)

  schema "trip_contacts" do
    field :name, :string
    field :category, :string
    field :country, :string
    field :city, :string
    field :phone, :string
    field :notes, :string
    field :lat, :float
    field :lon, :float
    field :open_24h, :boolean, default: false
    field :coordinates, :string, virtual: true

    belongs_to :trip, Trip

    timestamps(type: :utc_datetime)
  end

  def categories, do: @categories

  @doc false
  def changeset(contact, attrs) do
    contact
    |> cast(attrs, [:name, :category, :country, :city, :phone, :notes, :open_24h, :coordinates])
    # A cleared field is cast to nil; String.trim/1 alone would crash on it.
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :category])
    |> validate_length(:name, max: 120)
    |> validate_length(:country, max: 120)
    |> validate_length(:city, max: 120)
    |> validate_inclusion(:category, @categories)
    |> validate_phone()
    |> put_place()
  end

  # The place is optional: clearing the coordinates removes it.
  defp put_place(changeset) do
    case fetch_change(changeset, :coordinates) do
      {:ok, nil} -> changeset |> put_change(:lat, nil) |> put_change(:lon, nil)
      _ -> Stop.put_coordinates(changeset)
    end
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
