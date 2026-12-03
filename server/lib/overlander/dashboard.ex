defmodule Overlander.Dashboard do
  @moduledoc """
  What a person sees on the dashboard (PL-01, PL-02, US-02): the trip in
  progress and its day, that day's route, the last known position and the
  cards (car, internet, power, phone), live. Readers are a shortlist the
  owner approved, so everyone sees the same as the owner (#153).

  The day is today on the wall clock of the zone today's day of the trip
  starts in (`Day.zones/2`; the trip's zone outside its days, UTC with no
  trip in progress). Each leg's line follows the road as OSRM found it
  (#145); until the road is known, it joins the stops. The result carries no
  reading, stop or day struct, only what the screen shows.
  """

  alias Overlander.Health
  alias Overlander.Telemetry
  alias Overlander.Trips
  alias Overlander.Trips.{Day, Leg}

  # Health sources behind the cards: car, internet, power, phone.
  @card_sources ["obd", "starlink", "bluetti", "iphone"]

  @type t :: %{
          zone: String.t(),
          trip_name: String.t() | nil,
          day: %{position: pos_integer(), date: Date.t(), title: String.t() | nil} | nil,
          mode: :road | :parked,
          legs: [%{name: String.t(), stops: [map()], line: [[float()]]}],
          position: map() | nil,
          cards: [Health.Tile.t()]
        }

  @doc "The dashboard at `now`."
  @spec view(DateTime.t()) :: t()
  def view(now \\ DateTime.utc_now()) do
    trip = Trips.trip_in_progress()
    zone = zone_at(trip, now)
    date = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    day = trip && Trips.day_on(trip, date)
    latest = Telemetry.latest_by_source()

    %{
      zone: zone,
      trip_name: trip && trip.name,
      day: day && %{position: day.position, date: date, title: day.title},
      mode: Trips.mode_at(now),
      legs: if(day, do: Enum.map(day.legs, &leg/1), else: []),
      position: position(latest["iphone"]),
      cards: cards(latest, now)
    }
  end

  @doc """
  The zone the day `now` falls on starts in, whose date is "today" (UTC with
  no trip). Which day that is comes from the trip's zone, so it can be off by
  the zones' difference around midnight.
  """
  @spec zone_at(Overlander.Trips.Trip.t() | nil, DateTime.t()) :: String.t()
  def zone_at(nil, _now), do: "Etc/UTC"

  def zone_at(trip, now) do
    date = now |> DateTime.shift_zone!(trip.time_zone) |> DateTime.to_date()

    case Trips.day_on(trip, date) do
      nil -> trip.time_zone
      day -> day |> Day.zones(trip) |> elem(0)
    end
  end

  defp leg(leg) do
    stops = Enum.map(leg.stops, &%{name: &1.name, lat: &1.lat, lon: &1.lon})
    %{name: leg.name, stops: stops, line: Leg.road(leg) || Enum.map(stops, &[&1.lat, &1.lon])}
  end

  defp position(%{data: %{"lat" => lat, "lon" => lon}, ts: ts})
       when is_number(lat) and is_number(lon),
       do: %{lat: lat, lon: lon, at: ts}

  defp position(_reading), do: nil

  # Without the reading itself: the screen needs only the verdict and its age.
  defp cards(latest, now) do
    Health.tile_sources()
    |> Enum.map(&Health.tile(&1, latest[&1], now))
    |> Health.judge(Health.expected_state())
    |> Enum.filter(&(&1.source in @card_sources))
    |> Enum.sort_by(&Enum.find_index(@card_sources, fn source -> source == &1.source end))
    |> Enum.map(fn tile ->
      age = tile.reading && max(DateTime.diff(now, tile.reading.ts, :second), 0)
      %{tile | reading: nil, age_seconds: age}
    end)
  end
end
