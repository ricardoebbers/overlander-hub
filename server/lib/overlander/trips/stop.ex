defmodule Overlander.Trips.Stop do
  @moduledoc """
  A point on a leg. Coordinates are entered as one "lat, lon" text, the way
  map apps copy them; the stop form's map and address search fill that same
  text (`OverlanderWeb.TripLive.StopPicker`).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.Leg

  @type t :: %__MODULE__{}

  # Same list as contracts/trip.schema.json.
  @kinds ~w(start fuel charger rest border sight lodging end)

  schema "trip_stops" do
    field :position, :integer
    field :name, :string
    field :kind, :string
    field :lat, :float
    field :lon, :float
    field :notes, :string
    field :coordinates, :string, virtual: true

    belongs_to :leg, Leg

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds

  @doc false
  def changeset(stop, attrs) do
    stop
    |> cast(attrs, [:name, :kind, :notes, :coordinates])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :kind])
    |> validate_length(:name, max: 120)
    |> validate_inclusion(:kind, @kinds)
    |> put_coordinates()
    |> validate_required([:lat, :lon],
      message: dgettext_noop("errors", "enter coordinates as \"lat, lon\"")
    )
  end

  @doc "The \"lat, lon\" text for a stored stop or lodging."
  @spec coordinates_text(map()) :: String.t()
  def coordinates_text(%{lat: lat, lon: lon}) when is_float(lat) and is_float(lon),
    do: "#{lat}, #{lon}"

  def coordinates_text(_stop), do: ""

  @doc """
  Parses "lat, lon" (comma, semicolon or spaces between; decimal points).
  Returns `{:ok, {lat, lon}}` or `:error`.
  """
  @spec parse_coordinates(String.t()) :: {:ok, {float(), float()}} | :error
  def parse_coordinates(text) when is_binary(text) do
    with [lat_s, lon_s] <- String.split(String.trim(text), ~r/\s*[,;]\s*|\s+/, trim: true),
         {lat, ""} <- Float.parse(lat_s),
         {lon, ""} <- Float.parse(lon_s),
         true <- lat >= -90 and lat <= 90 and lon >= -180 and lon <= 180 do
      {:ok, {lat, lon}}
    else
      _ -> :error
    end
  end

  def parse_coordinates(_), do: :error

  @doc "Turns a `:coordinates` change into `:lat` and `:lon`, or an error on it."
  def put_coordinates(changeset) do
    case fetch_change(changeset, :coordinates) do
      {:ok, text} ->
        case parse_coordinates(text) do
          {:ok, {lat, lon}} ->
            changeset |> put_change(:lat, lat) |> put_change(:lon, lon)

          :error ->
            add_error(
              changeset,
              :coordinates,
              dgettext_noop("errors", "use \"lat, lon\", e.g. -12.5, -45.25")
            )
        end

      :error ->
        changeset
    end
  end
end
