defmodule Overlander.Trips.Daylight do
  @moduledoc """
  Sunrise, sunset and civil twilight (dawn and dusk: the sun 6° below the
  horizon) for a date and a position, and how much of a driving day's planned
  hours fall in the dark. Worked out here from the date and the position
  alone, with NOAA's solar equations (after Meeus, "Astronomical Algorithms"):
  accurate to a minute or two, no service is asked. Within a fraction of a
  degree of polar day or night (a night whose sun just skims 6° below the
  horizon, say) the sun moves so slowly near the threshold that the times, or
  whether there is a dawn at all, can be further off.
  """

  alias Overlander.Trips.{Day, Stop, Trip}

  # Sunrise and sunset: the sun's upper edge on the horizon, with standard
  # refraction (34') and the sun's radius (16'). Dawn and dusk: civil twilight.
  @sun_zenith 90.833
  @light_zenith 96.0

  @typedoc "Rise and set as UTC instants (whole minutes), or above or below all day."
  @type span :: {DateTime.t(), DateTime.t()} | :up | :down

  @typedoc "`sun`: sunrise and sunset; `light`: dawn and dusk."
  @type sun :: %{sun: span(), light: span()}

  @typedoc """
  What a day with legs shows: why there are no sun times, or the sun at its
  first stop (in the zone the day starts in) and at its last (in the zone it
  ends in), with the minutes of driving before first light and after dark,
  or `:no_hours` when the day has no driving hours to check.
  """
  @type day ::
          :no_stops
          | :no_date
          | %{
              stops: [{Stop.t(), String.t(), sun()}],
              dark: {non_neg_integer(), non_neg_integer()} | :no_hours
            }

  @doc """
  Sunrise, sunset, dawn and dusk on `date` at `lat`, `lon` (degrees, north
  and east positive). Each is `:up` when the sun stays above that altitude all
  day (polar day; for `light`, a night that never gets dark) and `:down` when
  it stays below (polar night).
  """
  @spec sun(Date.t(), number(), number()) :: sun()
  def sun(%Date{} = date, lat, lon),
    do: %{sun: span(date, lat, lon, @sun_zenith), light: span(date, lat, lon, @light_zenith)}

  @doc "Sun times and dark driving for a day with legs (`t:day/0`); nil for a rest day."
  @spec day(Trip.t(), Day.t()) :: day() | nil
  def day(%Trip{}, %Day{legs: []}), do: nil

  def day(%Trip{} = trip, %Day{} = day) do
    stops = Enum.flat_map(day.legs, & &1.stops)
    date = Trip.day_date(trip, day.position)

    cond do
      stops == [] ->
        :no_stops

      date == nil ->
        :no_date

      true ->
        {from, to} = Day.zones(day, trip)
        first = {hd(stops), from, sun(date, hd(stops).lat, hd(stops).lon)}
        last = {List.last(stops), to, sun(date, List.last(stops).lat, List.last(stops).lon)}

        %{stops: Enum.uniq([first, last]), dark: dark(day, date, first, last)}
    end
  end

  defp dark(%Day{drive_start: nil, drive_end: nil}, _date, _first, _last), do: :no_hours

  defp dark(day, date, {_, from, first_sun}, {_, to, last_sun}) do
    start = day.drive_start && Trip.instant(date, day.drive_start, from)
    finish = day.drive_end && Trip.instant(date, day.drive_end, to)
    dawn = dawn(first_sun.light, date, from)
    dusk = dusk(last_sun.light, date, to)

    before = if start && dawn, do: minutes(start, earliest(dawn, finish)), else: 0
    later = if finish && dusk, do: minutes(latest(dusk, start), finish), else: 0
    # Both can reach across the whole drive only when no light comes between them.
    later = if start && finish, do: min(later, minutes(start, finish) - before), else: later

    {before, later}
  end

  # A stop that never gets dark has no dawn to drive before nor dusk to drive
  # after; one that never gets light is dark from midnight to midnight.
  defp dawn(:up, _date, _zone), do: nil
  defp dawn(:down, date, zone), do: Trip.instant(Date.add(date, 1), ~T[00:00:00], zone)
  defp dawn({dawn, _dusk}, _date, _zone), do: dawn

  defp dusk(:up, _date, _zone), do: nil
  defp dusk(:down, date, zone), do: Trip.instant(date, ~T[00:00:00], zone)
  defp dusk({_dawn, dusk}, _date, _zone), do: dusk

  defp earliest(at, nil), do: at
  defp earliest(at, other), do: Enum.min([at, other], DateTime)

  defp latest(at, nil), do: at
  defp latest(at, other), do: Enum.max([at, other], DateTime)

  defp minutes(from, to), do: max(div(DateTime.diff(to, from), 60), 0)

  # ── Solar equations (NOAA) ─────────────────────────────────────────────

  # Times are minutes after 00:00 UTC on `date`. The first guess takes the
  # sun's place at local noon; each event is then worked out again with the
  # sun's place at that first guess.
  defp span(date, lat, lon, zenith) do
    noon = solar_noon(date, 720 - 4 * lon, lon)

    case hour_angle(date, noon, lat, zenith) do
      {:ok, angle} ->
        rise = event(date, lat, lon, zenith, noon - 4 * angle, -1)
        set = event(date, lat, lon, zenith, noon + 4 * angle, 1)
        {instant(date, rise), instant(date, set)}

      polar ->
        polar
    end
  end

  defp event(date, lat, lon, zenith, guess, side) do
    case hour_angle(date, guess, lat, zenith) do
      {:ok, angle} -> solar_noon(date, guess, lon) + side * 4 * angle
      # Right at the edge of polar day or night: keep the first guess.
      _polar -> guess
    end
  end

  defp solar_noon(date, minutes, lon) do
    {_declination, equation_of_time} = position(date, minutes)
    720 - 4 * lon - equation_of_time
  end

  # The sun's hour angle (degrees) when it is at `zenith`, or :up / :down
  # when it never gets that low / that high that day.
  defp hour_angle(date, minutes, lat, zenith) do
    {declination, _equation_of_time} = position(date, minutes)
    lat = rad(lat)

    cos_angle =
      (:math.cos(rad(zenith)) - :math.sin(lat) * :math.sin(declination)) /
        (:math.cos(lat) * :math.cos(declination))

    cond do
      cos_angle > 1 -> :down
      cos_angle < -1 -> :up
      true -> {:ok, deg(:math.acos(cos_angle))}
    end
  end

  # The sun's declination (radians) and the equation of time (minutes) at
  # `minutes` after 00:00 UTC on `date`.
  defp position(date, minutes) do
    # Julian centuries since J2000.0 (2000-01-01 12:00).
    t = (Date.diff(date, ~D[2000-01-01]) - 0.5 + minutes / 1440) / 36_525

    mean_longitude = rad(280.46646 + t * (36_000.76983 + t * 0.0003032))
    mean_anomaly = rad(357.52911 + t * (35_999.05029 - 0.0001537 * t))
    eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)

    center =
      :math.sin(mean_anomaly) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
        :math.sin(2 * mean_anomaly) * (0.019993 - 0.000101 * t) +
        :math.sin(3 * mean_anomaly) * 0.000289

    omega = rad(125.04 - 1934.136 * t)
    longitude = rad(deg(mean_longitude) + center - 0.00569 - 0.00478 * :math.sin(omega))

    obliquity =
      rad(
        23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60 +
          0.00256 * :math.cos(omega)
      )

    declination = :math.asin(:math.sin(obliquity) * :math.sin(longitude))
    y = :math.pow(:math.tan(obliquity / 2), 2)

    equation_of_time =
      4 *
        deg(
          y * :math.sin(2 * mean_longitude) -
            2 * eccentricity * :math.sin(mean_anomaly) +
            4 * eccentricity * y * :math.sin(mean_anomaly) * :math.cos(2 * mean_longitude) -
            0.5 * y * y * :math.sin(4 * mean_longitude) -
            1.25 * eccentricity * eccentricity * :math.sin(2 * mean_anomaly)
        )

    {declination, equation_of_time}
  end

  defp instant(date, minutes) do
    date
    |> DateTime.new!(~T[00:00:00], "Etc/UTC")
    |> DateTime.add(round(minutes) * 60, :second)
  end

  defp rad(degrees), do: degrees * :math.pi() / 180
  defp deg(radians), do: radians * 180 / :math.pi()
end
