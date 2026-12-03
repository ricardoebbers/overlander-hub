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

  test "driving times read to the nearest minute, hours from 60 minutes on" do
    assert Labels.duration(0) == "0 min"
    assert Labels.duration(2_699) == "45 min"
    assert Labels.duration(3_569) == "59 min"
    assert Labels.duration(3_570) == "1 h 00 min"
    assert Labels.duration(7_500) == "2 h 05 min"
    assert Labels.duration(100_000) == "27 h 47 min"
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

  describe "sun_times/3 and dark/1" do
    alias Overlander.Trips.{Day, Stop}

    defp at(time), do: DateTime.new!(~D[2026-03-20], time, "Etc/UTC")
    defp sun_at(sun), do: {%Stop{name: "Ponto A"}, "Etc/GMT+3", sun}

    test "times in the stop's zone; polar day and night in words" do
      day = %Day{}
      spans = {at(~T[06:04:00]), at(~T[18:11:00])}
      light = {at(~T[05:44:00]), at(~T[18:31:00])}

      assert Labels.sun_times(@trip, day, sun_at(%{sun: spans, light: light})) ==
               "Ponto A: amanhecer 02:44 · nascer do sol 03:04 · pôr do sol 15:11 · anoitecer 15:31"

      assert Labels.sun_times(@trip, day, sun_at(%{sun: spans, light: :up})) ==
               "Ponto A: nascer do sol 03:04 · pôr do sol 15:11 · crepúsculo a noite toda, nunca escurece"

      assert Labels.sun_times(@trip, day, sun_at(%{sun: :up, light: :up})) ==
               "Ponto A: o sol não se põe (dia polar)"

      assert Labels.sun_times(@trip, day, sun_at(%{sun: :down, light: light})) ==
               "Ponto A: o sol não nasce (noite polar) · crepúsculo 02:44–15:31"

      assert Labels.sun_times(@trip, day, sun_at(%{sun: :down, light: :down})) ==
               "Ponto A: o sol não nasce (noite polar), escuro o dia todo"

      # A day that crosses zones names the zone at each stop.
      assert Labels.sun_times(
               @trip,
               %Day{end_time_zone: "Etc/GMT+3"},
               sun_at(%{sun: :up, light: :up})
             ) ==
               "Ponto A (Etc/GMT+3): o sol não se põe (dia polar)"
    end

    test "minutes in the dark, in words" do
      assert Labels.dark({0, 0}) == nil
      assert Labels.dark({1, 0}) == "1 minuto de direção antes do amanhecer"

      assert Labels.dark({43, 29}) ==
               "43 minutos de direção antes do amanhecer · 29 minutos de direção depois de escurecer"

      Gettext.put_locale(OverlanderWeb.Gettext, "es")
      assert Labels.dark({0, 2}) == "2 minutos de manejo después del anochecer"
    end
  end

  describe "booking_url/3 (#120)" do
    # Made-up listings; the dates only go into the link, which is never fetched.
    @check_in ~D[2030-05-12]

    test "a Booking.com link takes checkin and checkout, keeping its other parameters" do
      assert Labels.booking_url(
               "https://www.booking.com/hotel/xx/pousada-teste.html?lang=pt-br&checkin=2029-01-01",
               @check_in,
               2
             ) ==
               {"https://www.booking.com/hotel/xx/pousada-teste.html?lang=pt-br&checkin=2030-05-12&checkout=2030-05-14",
                true}

      assert {"https://booking.com/hotel/xx/teste.html?checkin=2030-05-12&checkout=2030-05-13",
              true} = Labels.booking_url("https://booking.com/hotel/xx/teste.html", @check_in, 1)
    end

    test "an Airbnb listing takes check_in and check_out, on any of its country sites" do
      for host <- ~w(www.airbnb.com airbnb.com www.airbnb.com.br www.airbnb.es www.airbnb.co.uk) do
        assert Labels.booking_url("https://#{host}/rooms/12345#photos", @check_in, 3) ==
                 {"https://#{host}/rooms/12345?check_in=2030-05-12&check_out=2030-05-15#photos",
                  true}
      end

      # Only a listing: a search page names its dates otherwise.
      assert Labels.booking_url("https://www.airbnb.com/s/teste", @check_in, 1) ==
               {"https://www.airbnb.com/s/teste", false}
    end

    test "any other site, a look-alike host or an undecided date keeps the plain link" do
      for url <- [
            "https://example.com/pousada-teste?checkin=x",
            "https://booking.com.example.com/hotel/x.html",
            "https://notbooking.com/hotel/x.html",
            "https://airbnb.example.com/rooms/1"
          ] do
        assert Labels.booking_url(url, @check_in, 1) == {url, false}
      end

      url = "https://www.booking.com/hotel/xx/teste.html"
      assert Labels.booking_url(url, nil, 1) == {url, false}
    end
  end

  describe "stay_searches/5 (#204)" do
    test "a night's searches carry the town, the dates and the travellers" do
      assert [{"Booking.com", booking}, {"Airbnb", airbnb}] =
               Labels.stay_searches("Vila Teste & Mar", ~D[2030-05-12], 2, 2, 1)

      assert "https://www.booking.com/searchresults.html?" <> query = booking

      assert URI.decode_query(query) == %{
               "ss" => "Vila Teste & Mar",
               "checkin" => "2030-05-12",
               "checkout" => "2030-05-14",
               "group_adults" => "2",
               "nflt" => "hotelfacility=4"
             }

      assert "https://www.airbnb.com/s/Vila%20Teste%20%26%20Mar/homes?" <> query = airbnb

      assert URI.decode_query(query) == %{
               "checkin" => "2030-05-12",
               "checkout" => "2030-05-14",
               "adults" => "2",
               "pets" => "1"
             }
    end

    test "without a departure or travellers, the sites' own defaults" do
      assert Labels.stay_searches("Vila Teste", nil, 1, 0, 0) == [
               {"Booking.com", "https://www.booking.com/searchresults.html?ss=Vila+Teste"},
               {"Airbnb", "https://www.airbnb.com/s/Vila%20Teste/homes"}
             ]
    end
  end

  test "walking directions from a stay to a supermarket" do
    url = Labels.walking_url(%{lat: -30.5, lon: -20.25}, %{lat: -30.501, lon: -20.249})
    assert "https://www.google.com/maps/dir/?" <> query = url

    assert URI.decode_query(query) == %{
             "api" => "1",
             "origin" => "-30.5,-20.25",
             "destination" => "-30.501,-20.249",
             "travelmode" => "walking"
           }
  end
end
