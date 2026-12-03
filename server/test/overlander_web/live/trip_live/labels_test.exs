defmodule OverlanderWeb.TripLive.LabelsTest do
  use ExUnit.Case, async: false

  alias Overlander.Trips.Trip
  alias OverlanderWeb.TripLive.Labels

  @trip %Trip{departure_date: ~D[2026-05-10], departure_time: ~T[07:30:00], time_zone: "Etc/UTC"}

  setup do
    on_exit(fn -> Gettext.put_locale(OverlanderWeb.Gettext, "pt_BR") end)
  end

  test "dates and weekdays follow the locale" do
    expected = [
      {"pt_BR", "Dia 2 · seg 11/05", "Saída: 10/05/2026 07:30 (Etc/UTC)"},
      {"es", "Día 2 · lun 11/05", "Salida: 10/05/2026 07:30 (Etc/UTC)"},
      {"en", "Day 2 · Mon 05/11", "Departure: 05/10/2026 07:30 (Etc/UTC)"}
    ]

    for {locale, heading, departure} <- expected do
      Gettext.put_locale(OverlanderWeb.Gettext, locale)
      assert Labels.day_heading(@trip, 2) == heading
      assert Labels.departure(@trip) == departure
    end
  end

  describe "directions_urls/1" do
    # Made-up stops in the South Atlantic, west to east along one parallel.
    defp stops(n), do: for(i <- 1..n//1, do: %{lat: -30.5, lon: -20.0 + i})

    defp query(url) do
      assert "https://www.google.com/maps/dir/?" <> query = url
      URI.decode_query(query)
    end

    test "fewer than two stops make no link" do
      assert Labels.directions_urls([]) == []
      assert Labels.directions_urls(stops(1)) == []
    end

    test "two stops go from the first to the last, with no waypoints" do
      assert [url] = Labels.directions_urls(stops(2))

      assert query(url) == %{
               "api" => "1",
               "origin" => "-30.5,-19.0",
               "destination" => "-30.5,-18.0",
               "travelmode" => "driving"
             }
    end

    test "the stops in between are waypoints, in order" do
      assert [url] = Labels.directions_urls(stops(5))
      assert url =~ "waypoints=-30.5%2C-18.0%7C-30.5%2C-17.0%7C-30.5%2C-16.0"
      assert %{"origin" => "-30.5,-19.0", "destination" => "-30.5,-15.0"} = query(url)
      assert query(url)["waypoints"] == "-30.5,-18.0|-30.5,-17.0|-30.5,-16.0"
    end

    test "a longer leg splits in parts of 3 waypoints that share their boundary stop" do
      coordinates = fn url ->
        q = query(url)
        waypoints = if q["waypoints"], do: String.split(q["waypoints"], "|"), else: []
        [q["origin"]] ++ waypoints ++ [q["destination"]]
      end

      all = Enum.map(stops(10), &"#{&1.lat},#{&1.lon}")
      parts = 10 |> stops() |> Labels.directions_urls() |> Enum.map(coordinates)

      assert parts == [Enum.slice(all, 0..4), Enum.slice(all, 4..8), Enum.slice(all, 8..9)]
      assert Enum.all?(parts, &(length(&1) <= Labels.directions_stops()))
      assert length(Labels.directions_urls(stops(9))) == 2
      assert length(Labels.directions_urls(stops(6))) == 2
    end

    test "coordinates keep their sign and decimals" do
      assert [url] =
               Labels.directions_urls([%{lat: -45.125, lon: -140.75}, %{lat: 0.0, lon: 0.5}])

      assert %{"origin" => "-45.125,-140.75", "destination" => "0.0,0.5"} = query(url)
    end

    test "coordinates next to the equator or the prime meridian stay in decimals" do
      near_zero = [%{lat: 5.0e-5, lon: -1.0e-5}, %{lat: -3.0e-6, lon: 0.5}]
      assert [url] = Labels.directions_urls(near_zero)
      assert %{"origin" => "0.00005,-0.00001", "destination" => "-0.000003,0.5"} = query(url)
      assert Labels.map_url(hd(near_zero)) =~ "mlat=0.00005&mlon=-0.00001#map=14/0.00005/-0.00001"
    end
  end
end
