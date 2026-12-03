defmodule Overlander.Trips.DaylightTest do
  use ExUnit.Case, async: true

  alias Overlander.Trips.{Day, Daylight, Leg, Stop, Trip}

  # Reference times (UTC) from PyEphem 4.2.1, an independent VSOP87-based
  # ephemeris, with the USNO conventions the formula uses: sunrise and sunset
  # when the sun's upper edge is 34' below the horizon (refraction), dawn and
  # dusk when its centre is 6° below. Every position is open ocean.
  defp assert_near(%DateTime{} = actual, expected) do
    expected = DateTime.from_naive!(expected, "Etc/UTC")

    assert abs(DateTime.diff(actual, expected)) <= 120,
           "#{actual} is more than two minutes from #{expected}"
  end

  defp assert_times(sun, {rise, set}, {dawn, dusk}) do
    {actual_rise, actual_set} = sun.sun
    {actual_dawn, actual_dusk} = sun.light
    assert_near(actual_rise, rise)
    assert_near(actual_set, set)
    assert_near(actual_dawn, dawn)
    assert_near(actual_dusk, dusk)
  end

  describe "sun/3" do
    test "the equator at the March equinox: about 12 h 07 min of sun, noon 7 min late" do
      Daylight.sun(~D[2026-03-20], 0.0, 0.0)
      |> assert_times(
        {~N[2026-03-20 06:04:10], ~N[2026-03-20 18:10:41]},
        {~N[2026-03-20 05:43:31], ~N[2026-03-20 18:31:20]}
      )
    end

    test "mid-latitudes, south and north, sunset after midnight UTC" do
      Daylight.sun(~D[2026-12-21], -30.5, -20.25)
      |> assert_times(
        {~N[2026-12-21 06:15:23], ~N[2026-12-21 20:22:47]},
        {~N[2026-12-21 05:47:44], ~N[2026-12-21 20:50:27]}
      )

      Daylight.sun(~D[2026-05-10], -30.5, -20.25)
      |> assert_times(
        {~N[2026-05-10 07:56:30], ~N[2026-05-10 18:37:56]},
        {~N[2026-05-10 07:31:11], ~N[2026-05-10 19:03:16]}
      )

      Daylight.sun(~D[2026-06-21], 35.0, -150.0)
      |> assert_times(
        {~N[2026-06-21 14:46:31], ~N[2026-06-22 05:17:16]},
        {~N[2026-06-21 14:16:45], ~N[2026-06-22 05:47:02]}
      )
    end

    test "a night that never gets dark, north and south" do
      %{sun: {rise, set}, light: :up} = Daylight.sun(~D[2026-06-21], 62.0, -30.0)
      assert_near(rise, ~N[2026-06-21 04:09:24])
      assert_near(set, ~N[2026-06-21 23:54:14])

      %{sun: {rise, set}, light: :up} = Daylight.sun(~D[2026-12-21], -65.0, -30.0)
      assert_near(rise, ~N[2026-12-21 02:56:46])
      assert_near(set, ~N[2026-12-22 00:59:31])
    end

    test "polar night with twilight, polar night, polar day" do
      %{sun: :down, light: {dawn, dusk}} = Daylight.sun(~D[2026-12-21], 70.0, 0.0)
      assert_near(dawn, ~N[2026-12-21 09:54:25])
      assert_near(dusk, ~N[2026-12-21 14:01:41])

      assert Daylight.sun(~D[2026-12-21], 80.0, 0.0) == %{sun: :down, light: :down}
      assert Daylight.sun(~D[2026-06-21], 80.0, 0.0) == %{sun: :up, light: :up}
      assert Daylight.sun(~D[2026-06-21], -80.0, 0.0) == %{sun: :down, light: :down}
    end
  end

  describe "day/2" do
    defp trip(attrs \\ []),
      do: struct(%Trip{departure_date: ~D[2026-03-20], time_zone: "Etc/UTC"}, attrs)

    defp stop(name, lat, lon), do: %Stop{name: name, lat: lat, lon: lon}

    defp day(attrs) do
      struct(
        %Day{position: 1, legs: [%Leg{stops: [stop("A", 0.0, 0.0), stop("B", 0.0, 0.0)]}]},
        attrs
      )
    end

    test "a rest day has none; a driving day without stops or date says why" do
      assert Daylight.day(trip(), %Day{position: 1, legs: []}) == nil
      assert Daylight.day(trip(), day(legs: [%Leg{stops: []}])) == :no_stops
      assert Daylight.day(trip(departure_date: nil), day([])) == :no_date
    end

    test "the first and last stop, each once, and no check without driving hours" do
      first = stop("A", 0.0, 0.0)
      last = stop("B", -30.5, -20.25)

      daylight =
        Daylight.day(
          trip(),
          day(
            legs: [%Leg{stops: [first]}, %Leg{stops: [stop("M", 1.0, 1.0)]}, %Leg{stops: [last]}]
          )
        )

      assert [{^first, "Etc/UTC", _}, {^last, "Etc/UTC", _}] = daylight.stops
      assert daylight.dark == :no_hours

      assert %{stops: [{^first, "Etc/UTC", _}]} =
               Daylight.day(trip(), day(legs: [%Leg{stops: [first]}]))
    end

    test "minutes before dawn at the first stop and after dusk at the last" do
      # Dawn 05:43 and dusk 18:31 UTC at both stops.
      assert %{dark: {before, later}} =
               Daylight.day(trip(), day(drive_start: ~T[05:00:00], drive_end: ~T[19:00:00]))

      assert_in_delta before, 43, 2
      assert_in_delta later, 29, 2

      assert %{dark: {0, 0}} =
               Daylight.day(trip(), day(drive_start: ~T[06:00:00], drive_end: ~T[18:00:00]))

      assert %{dark: {before, 0}} = Daylight.day(trip(), day(drive_start: ~T[05:00:00]))
      assert_in_delta before, 43, 2

      # A drive that ends before dawn is dark only while it lasts.
      assert %{dark: {60, 0}} =
               Daylight.day(trip(), day(drive_start: ~T[03:00:00], drive_end: ~T[04:00:00]))
    end

    test "driving ends in the zone the day ends in" do
      # 19:00 at UTC+2 is 17:00 UTC, before dusk at 18:31 UTC.
      crossing =
        day(drive_start: ~T[06:00:00], drive_end: ~T[19:00:00], end_time_zone: "Etc/GMT-2")

      assert %{dark: {0, 0}, stops: [_, {_, "Etc/GMT-2", _}]} = Daylight.day(trip(), crossing)
    end

    test "moving the departure moves the date the sun is worked out for" do
      # Dusk at this stop: 20:50 UTC on 2026-12-21, 19:03 UTC on 2026-05-10.
      evening = day(legs: [%Leg{stops: [stop("S", -30.5, -20.25)]}], drive_end: ~T[20:00:00])

      assert %{dark: {0, 0}} = Daylight.day(trip(departure_date: ~D[2026-12-21]), evening)
      assert %{dark: {0, later}} = Daylight.day(trip(departure_date: ~D[2026-05-10]), evening)
      assert_in_delta later, 57, 2
    end

    test "polar night is dark for the whole drive, polar day never" do
      north =
        day(
          legs: [%Leg{stops: [stop("N", 80.0, 0.0)]}],
          drive_start: ~T[09:00:00],
          drive_end: ~T[15:00:00]
        )

      assert %{dark: {360, 0}} = Daylight.day(trip(departure_date: ~D[2026-12-21]), north)
      assert %{dark: {0, 0}} = Daylight.day(trip(departure_date: ~D[2026-06-21]), north)

      # Only a start: dark from it to the end of the day.
      assert %{dark: {900, 0}} =
               Daylight.day(trip(departure_date: ~D[2026-12-21]), %{north | drive_end: nil})
    end
  end
end
