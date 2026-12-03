defmodule Overlander.Trips.StayCandidate do
  @moduledoc """
  A place the owner compares for the stay that starts on a day (#120): the
  figures they weigh, as they read them on the date in `checked_on` (entered
  by hand, never fetched from the link), a favourite mark, and a few nearby
  supermarkets. Like a lodging it hangs off the day it checks in on and lasts
  `nights` nights; picking it makes it that day's lodging
  (`Overlander.Trips.pick_stay_candidate/2`). Coordinates are entered as
  "lat, lon", with the same map and search as a stop.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Contact, Day, Lodging, Stop, Supermarket}

  @type t :: %__MODULE__{}

  schema "trip_stay_candidates" do
    field :name, :string
    field :lat, :float
    field :lon, :float
    field :nights, :integer, default: 1
    field :address, :string
    field :phone, :string
    field :booking_url, :string
    field :rating, :float
    field :reviews, :integer
    field :price_per_night, :decimal
    field :currency, :string
    field :pet_policy, :string
    field :parking, :string
    field :air_conditioning, :boolean, default: false
    field :centre_km, :float
    field :notes, :string
    field :favourite, :boolean, default: false
    field :checked_on, :date
    field :coordinates, :string, virtual: true

    belongs_to :day, Day
    embeds_many :supermarkets, Supermarket, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(candidate, attrs) do
    candidate
    |> cast(attrs, [
      :name,
      :coordinates,
      :nights,
      :address,
      :phone,
      :booking_url,
      :rating,
      :reviews,
      :price_per_night,
      :currency,
      :pet_policy,
      :parking,
      :air_conditioning,
      :centre_km,
      :notes,
      :favourite,
      :checked_on
    ])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> update_change(:currency, &(&1 && String.upcase(String.trim(&1))))
    |> validate_required([:name, :nights])
    |> validate_length(:name, max: 120)
    |> validate_length(:address, max: 200)
    |> validate_length(:pet_policy, max: 500)
    |> validate_length(:parking, max: 500)
    |> validate_length(:notes, max: 5000)
    |> validate_number(:nights, greater_than_or_equal_to: 1, less_than_or_equal_to: 365)
    |> validate_number(:rating, greater_than_or_equal_to: 0, less_than_or_equal_to: 10)
    |> validate_number(:reviews, greater_than_or_equal_to: 0, less_than: 10_000_000)
    |> validate_number(:price_per_night, greater_than_or_equal_to: 0, less_than: 10_000_000)
    |> validate_format(:currency, ~r/^[A-Z]{3}$/,
      message: dgettext_noop("errors", "use a 3-letter code, e.g. BRL")
    )
    |> validate_number(:centre_km, greater_than_or_equal_to: 0, less_than: 1000)
    |> Lodging.validate_booking_url()
    |> Contact.validate_phone()
    |> Stop.put_coordinates()
    |> validate_required([:lat, :lon],
      message: dgettext_noop("errors", "enter coordinates as \"lat, lon\"")
    )
    |> cast_embed(:supermarkets,
      sort_param: :supermarkets_sort,
      drop_param: :supermarkets_drop
    )
    |> validate_length(:supermarkets, max: 5)
  end
end
