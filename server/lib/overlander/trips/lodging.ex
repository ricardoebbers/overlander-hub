defmodule Overlander.Trips.Lodging do
  @moduledoc """
  The stay that starts on a day (AD-01): check-in that day, check-out `nights`
  days later, so check-in always comes before check-out. Like the day's date,
  the check-out day follows the days (AD-10). Coordinates are entered as
  "lat, lon", with the same map and search as a stop.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Contact, Day, StayCandidate, Stop}

  @type t :: %__MODULE__{}

  schema "trip_lodgings" do
    field :name, :string
    field :lat, :float
    field :lon, :float
    field :nights, :integer, default: 1
    field :check_in, :time
    field :check_out, :time
    field :address, :string
    field :phone, :string
    field :booking_url, :string
    field :pet_policy, :string
    field :parking, :string
    field :coordinates, :string, virtual: true

    belongs_to :day, Day
    # Set by picking a candidate (`Overlander.Trips.pick_stay_candidate/2`), never cast.
    belongs_to :stay_candidate, StayCandidate

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(lodging, attrs) do
    lodging
    |> cast(attrs, [
      :name,
      :coordinates,
      :nights,
      :check_in,
      :check_out,
      :address,
      :phone,
      :booking_url,
      :pet_policy,
      :parking
    ])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :nights])
    |> validate_length(:name, max: 120)
    |> validate_length(:address, max: 200)
    |> validate_number(:nights, greater_than_or_equal_to: 1, less_than_or_equal_to: 365)
    |> validate_booking_url()
    |> Contact.validate_phone()
    |> Stop.put_coordinates()
    |> validate_required([:lat, :lon],
      message: dgettext_noop("errors", "enter coordinates as \"lat, lon\"")
    )
  end

  @doc "A booking link is rendered as a link, so web addresses only: never javascript: or data: URLs."
  def validate_booking_url(changeset) do
    changeset
    |> update_change(:booking_url, &(&1 && String.trim(&1)))
    |> validate_length(:booking_url, max: 2000)
    |> validate_change(:booking_url, &web_link/2)
  end

  @doc """
  A `validate_change/3` check for a link the page renders: web addresses only,
  never javascript: or data: URLs. Also checks a road's sources.
  """
  def web_link(field, url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        []

      _ ->
        [{field, dgettext_noop("errors", "must be a link starting with https:// or http://")}]
    end
  end
end
