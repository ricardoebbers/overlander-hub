defmodule Overlander.Dashboard do
  @moduledoc """
  What a person sees on the dashboard (PL-01, PL-02, US-02): the trip in
  progress and its day, that day's route, the last known position and the
  cards (car, internet, power, phone), as of the moment their access profile
  allows.

  The profile is applied here, before anything reaches a screen:

    * Delay: `30min` sees everything as it was 30 minutes ago; `end_of_day`
      as it was at the end of the previous day, on the wall clock of the zone
      today's day of the trip starts in (`Day.zones/2`; the trip's zone
      outside its days, UTC with no trip in progress). Readings taken after
      that moment are not read at all, and the route is that moment's day.
    * Precision: `city` gets the position and the route's stops snapped to
      the centre of a 0.1° grid cell (about 11 km), and the stops without
      their names. Each leg's line follows the road as OSRM found it
      (#145), unsnapped, for everyone: it is the plan, not a position.
      Until the road is known, the line joins the (snapped) stops.

  The owner always sees exact and live. The result carries no reading, stop
  or day struct, only what the screen shows.
  """

  alias Overlander.Accounts.{Scope, User}
  alias Overlander.Health
  alias Overlander.Telemetry
  alias Overlander.Trips
  alias Overlander.Trips.{Day, Leg, Trip}

  # Health sources behind the cards: car, internet, power, phone.
  @card_sources ["obd", "starlink", "bluetti", "iphone"]

  # Cells per degree of the city-level grid (0.1°: about 11 km of latitude).
  # shortcut: a grid cell, not the city's name or outline; revisit if readers need the place named (#140)
  @cells_per_degree 10

  @type point :: %{lat: float(), lon: float()}
  @type t :: %{
          delay: String.t(),
          precision: String.t(),
          as_of: DateTime.t(),
          zone: String.t(),
          trip_name: String.t() | nil,
          day: %{position: pos_integer(), date: Date.t(), title: String.t() | nil} | nil,
          mode: :road | :parked,
          legs: [%{name: String.t(), stops: [map()], line: [[float()]]}],
          position: map() | nil,
          cards: [Health.Tile.t()]
        }

  @doc "The dashboard for `scope` at `now`, filtered by its access profile."
  @spec view(Scope.t(), DateTime.t()) :: t()
  def view(%Scope{} = scope, now \\ DateTime.utc_now()) do
    {precision, delay} = profile(scope)
    zone = zone_at(Trips.trip_at(now), now)
    as_of = as_of(delay, now, zone)
    # The trip as it was then: a delayed reader does not see it start early.
    trip = Trips.trip_at(as_of)
    date = as_of |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    day = trip && Trips.day_on(trip, date)
    latest = Telemetry.latest_by_source(as_of)

    %{
      delay: delay,
      precision: precision,
      as_of: as_of,
      zone: zone,
      trip_name: trip && trip.name,
      day: day && %{position: day.position, date: date, title: day.title},
      mode: Trips.mode_at(as_of),
      legs: if(day, do: Enum.map(day.legs, &leg(&1, precision)), else: []),
      position: position(latest["iphone"], precision),
      cards: cards(latest, as_of, now)
    }
  end

  @doc """
  When `user` first sees on their dashboard something that happened at `at`
  (a trip starting or ending): at once for the owner and live readers, 30
  minutes later, or once the local day of `at` has ended in the zone `trip`'s
  day starts in. Notifications wait for it too (#144).
  """
  @spec visible_at(User.t(), DateTime.t(), Trip.t() | nil) :: DateTime.t()
  def visible_at(%User{} = user, at, trip) do
    case profile(%Scope{user: user}) do
      {_precision, "live"} -> at
      {_precision, "30min"} -> DateTime.add(at, 30, :minute)
      {_precision, "end_of_day"} -> next_midnight(at, zone_at(trip, at))
    end
  end

  defp next_midnight(at, zone) do
    at
    |> DateTime.shift_zone!(zone)
    |> DateTime.to_date()
    |> Date.add(1)
    |> Trip.instant(~T[00:00:00], zone)
  end

  defp profile(scope) do
    case scope do
      %Scope{user: %User{role: "owner"}} -> {"exact", "live"}
      %Scope{user: %User{location_precision: p, location_delay: d}} -> {p, d}
    end
  end

  # The zone the day `now` falls on starts in. Which day that is comes from
  # the trip's zone, so it can be off by the zones' difference around midnight.
  defp zone_at(nil, _now), do: "Etc/UTC"

  defp zone_at(trip, now) do
    date = now |> DateTime.shift_zone!(trip.time_zone) |> DateTime.to_date()

    case Trips.day_on(trip, date) do
      nil -> trip.time_zone
      day -> day |> Day.zones(trip) |> elem(0)
    end
  end

  defp as_of("live", now, _zone), do: now
  defp as_of("30min", now, _zone), do: DateTime.add(now, -30, :minute)

  # The last instant of the previous local day.
  defp as_of("end_of_day", now, zone) do
    now
    |> DateTime.shift_zone!(zone)
    |> DateTime.to_date()
    |> Trip.instant(~T[00:00:00], zone)
    |> DateTime.add(-1, :microsecond)
  end

  defp leg(leg, precision) do
    stops = Enum.map(leg.stops, &stop(&1, precision))
    %{name: leg.name, stops: stops, line: Leg.road(leg) || Enum.map(stops, &[&1.lat, &1.lon])}
  end

  defp stop(stop, "exact"), do: %{name: stop.name, lat: stop.lat, lon: stop.lon}
  defp stop(stop, "city"), do: Map.put(coarsen(stop.lat, stop.lon), :name, nil)

  defp position(nil, _precision), do: nil

  defp position(%{data: %{"lat" => lat, "lon" => lon}, ts: ts}, precision)
       when is_number(lat) and is_number(lon) do
    point = if precision == "exact", do: %{lat: lat, lon: lon}, else: coarsen(lat, lon)
    Map.put(point, :at, ts)
  end

  defp position(_reading, _precision), do: nil

  # Judged as they were at `as_of`, in the state the owner had set by then (so
  # a delayed reader sees neither later values nor a later parking), aged from `now`, and without the reading itself: a
  # reading's data can hold coordinates.
  defp cards(latest, as_of, now) do
    Health.tile_sources()
    |> Enum.map(&Health.tile(&1, latest[&1], as_of))
    |> Health.judge(Health.expected_state(as_of))
    |> Enum.filter(&(&1.source in @card_sources))
    |> Enum.sort_by(&Enum.find_index(@card_sources, fn source -> source == &1.source end))
    |> Enum.map(fn tile ->
      age = tile.reading && max(DateTime.diff(now, tile.reading.ts, :second), 0)
      %{tile | reading: nil, age_seconds: age}
    end)
  end

  @doc """
  The centre of the city-level grid cell that holds a point, rounded to two
  decimals.
  """
  @spec coarsen(number(), number()) :: point()
  def coarsen(lat, lon), do: %{lat: snap(lat, 90), lon: snap(lon, 180)}

  defp snap(value, limit) do
    cell =
      (value * @cells_per_degree * 1.0)
      |> Float.floor()
      |> trunc()
      |> max(-limit * @cells_per_degree)
      |> min(limit * @cells_per_degree - 1)

    Float.round((cell + 0.5) / @cells_per_degree, 2)
  end
end
