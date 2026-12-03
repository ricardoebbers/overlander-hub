defmodule Overlander.Trips.MapsLinkTest do
  # The fakes change shared config, so these run one at a time. Every link
  # here is made up, its places named "Teste" and out at sea.
  use ExUnit.Case, async: false

  alias Overlander.{FakeNominatim, FakeShortLink}
  alias Overlander.Trips.MapsLink
  alias OverlanderWeb.TripLive.Labels

  defp named(name), do: %{name: name, lat: nil, lon: nil, found: nil}
  defp at(name, lat, lon), do: %{name: name, lat: lat, lon: lon, found: nil}

  describe "full links" do
    test "directions with waypoints: names and coordinates in order, the view left out" do
      link =
        "https://www.google.com/maps/dir/Ilha+Teste/-30.5,-20.25/Boia+Teste,+Oceano+Atl%C3%A2ntico/" <>
          "@-30.75,-20.5,8z/data=!3m1!4b1!4m14!4m13!1m5!1m1!1s0x0:0x1!2m2!1d-20.1!2d-30.1!1m0!3e0"

      assert MapsLink.read(link) ==
               {:ok,
                [
                  named("Ilha Teste"),
                  at("-30.5,-20.25", -30.5, -20.25),
                  named("Boia Teste, Oceano Atlântico")
                ]}
    end

    test "directions from \"your location\" (no origin) start at the next point" do
      assert MapsLink.read("https://www.google.com/maps/dir//Boia+Teste/@-31,-21,9z") ==
               {:ok, [named("Boia Teste")]}
    end

    test "Maps URLs directions (api=1), like the editor's own links, come back in order" do
      stops = [%{lat: -30.5, lon: -20.25}, %{lat: -31.0, lon: -21.0}, %{lat: -31.5, lon: -21.75}]
      [link] = Labels.directions_urls(stops)

      assert {:ok, points} = MapsLink.read(link)

      assert Enum.map(points, &{&1.lat, &1.lon}) == [
               {-30.5, -20.25},
               {-31.0, -21.0},
               {-31.5, -21.75}
             ]

      assert MapsLink.read(
               "https://www.google.com/maps/dir/?api=1&destination=Farol+Teste&travelmode=driving"
             ) == {:ok, [named("Farol Teste")]}
    end

    test "a single place takes its own position from its data, not the map's view" do
      link =
        "https://www.google.com/maps/place/Farol+Teste/@-31.5,-21.5,15z/" <>
          "data=!4m6!3m5!1s0x0:0x2!8m2!3d-31.0001!4d-21.0002!16s%2Fg%2F0teste"

      assert MapsLink.read(link) == {:ok, [at("Farol Teste", -31.0001, -21.0002)]}

      # Without exactly one position in its data, it is a name to look up.
      assert MapsLink.read("https://www.google.com/maps/place/Farol+Teste/@-31.5,-21.5,15z") ==
               {:ok, [named("Farol Teste")]}

      assert MapsLink.read(
               "https://www.google.com/maps/place/Farol+Teste/data=!3d-31!4d-21!3d-32!4d-22"
             ) == {:ok, [named("Farol Teste")]}
    end

    test "a point given only by coordinates" do
      assert MapsLink.read("https://maps.google.com/?q=-30.5,-20.25") ==
               {:ok, [at("-30.5,-20.25", -30.5, -20.25)]}

      assert MapsLink.read("https://www.google.com/maps/search/-30.5,+-20.25?entry=tts") ==
               {:ok, [at("-30.5, -20.25", -30.5, -20.25)]}

      assert MapsLink.read("https://www.google.com/maps/search/?api=1&query=-30.5%2C-20.25") ==
               {:ok, [at("-30.5,-20.25", -30.5, -20.25)]}
    end

    test "a point given only by name, with a name longer than a stop's cut to fit" do
      assert MapsLink.read("https://maps.google.com/maps?q=Ilha+Teste,+Oceano&ftid=0x0:0x3") ==
               {:ok, [named("Ilha Teste, Oceano")]}

      # Copied with its accents rather than percent-encoded.
      assert MapsLink.read("https://www.google.com/maps/place/Ilha+São+Teste/") ==
               {:ok, [named("Ilha São Teste")]}

      long = String.duplicate("a", 150)
      assert {:ok, [%{name: name}]} = MapsLink.read("https://www.google.com/maps?q=" <> long)
      assert String.length(name) == 120
    end

    test "on Google's country domains, read like on www.google.com (#177)" do
      for host <-
            ~w(www.google.com.br google.com.br www.google.co.uk google.co.jp google.de
               www.google.pt maps.google.com.br maps.google.co.uk maps.google.de WWW.Google.COM.BR) do
        assert MapsLink.read("https://#{host}/maps/dir/Ilha+Teste/-30.5,-20.25/@-30,-20,8z") ==
                 {:ok, [named("Ilha Teste"), at("-30.5,-20.25", -30.5, -20.25)]},
               host
      end

      assert MapsLink.read("https://maps.google.com.br/?q=-30.5,-20.25") ==
               {:ok, [at("-30.5,-20.25", -30.5, -20.25)]}
    end

    test "a format it does not know is unreadable, never a guess" do
      for link <- [
            # Only a view of the map.
            "https://www.google.com/maps/@-30.5,-20.25,8z",
            "https://www.google.com/maps/place/@-30.5,-20.25,8z",
            "https://www.google.com/maps/dir/",
            "https://www.google.com/maps/dir/@-30.5,-20.25,8z/data=!4m2!4m1!3e0",
            "https://maps.google.com/",
            "https://maps.google.com/?cid=123456789",
            # Broken percent-encoding, not UTF-8.
            "https://www.google.com/maps/place/Ilha%E0%A4",
            "https://www.google.com/maps/place/Ilha%FFTeste",
            "https://www.google.com/maps?q=%20%20",
            # Longer than any Maps link.
            "https://www.google.com/maps/dir/" <> String.duplicate("a", 8_000),
            # More points than directions take.
            "https://www.google.com/maps/dir/" <> Enum.map_join(1..26, "/", &"Boia+#{&1}")
          ] do
        assert MapsLink.read(link) == {:error, :unreadable}, link
      end
    end
  end

  describe "refusals" do
    setup do
      FakeShortLink.start!(fn _ -> FakeShortLink.redirect("https://www.google.com/maps?q=x") end)
      :ok
    end

    test "only Google Maps links over https are accepted, and nothing else is requested" do
      for link <- [
            "http://maps.app.goo.gl/FakeLinkA1",
            "http://www.google.com/maps/dir/Ilha+Teste/Boia+Teste",
            "https://example.com/maps/dir/Ilha+Teste/Boia+Teste",
            "https://maps.app.goo.gl.example.com/FakeLinkA1",
            "https://user@maps.app.goo.gl/FakeLinkA1",
            "https://example.com\\@maps.app.goo.gl/FakeLinkA1",
            "https://maps.app.goo.gl/Fake Link",
            "https://maps.app.goo.gl:8443/FakeLinkA1",
            "https://maps.app.goo.gl/FakeLinkA1/more",
            "https://maps.app.goo.gl/",
            "https://www.google.com/search?q=Ilha+Teste",
            "https://www.google.com/mapsfake/dir/A/B",
            # Look-alikes of Google's country domains, and its other pages there.
            "https://google.com.evil.example/maps/dir/Ilha+Teste/Boia+Teste",
            "https://www.google.com.br.example.com/maps/dir/Ilha+Teste/Boia+Teste",
            "https://notgoogle.com.br/maps/dir/Ilha+Teste/Boia+Teste",
            "https://evilgoogle.de/maps/dir/Ilha+Teste/Boia+Teste",
            "https://google.example/maps/dir/Ilha+Teste/Boia+Teste",
            "https://google.com.b/maps/dir/Ilha+Teste/Boia+Teste",
            "https://google.co.uk.example/maps/dir/Ilha+Teste/Boia+Teste",
            "https://google.org.br/maps/dir/Ilha+Teste/Boia+Teste",
            "https://mail.google.com.br/maps/dir/Ilha+Teste/Boia+Teste",
            "https://www.maps.google.com.br/maps/dir/Ilha+Teste/Boia+Teste",
            "https://www.google.com.br./maps/dir/Ilha+Teste/Boia+Teste",
            "https://www.google.com.br/search?q=Ilha+Teste",
            "https://www.google.com.br/",
            "https://google.com.br/",
            "http://www.google.com.br/maps/dir/Ilha+Teste/Boia+Teste",
            "ftp://maps.app.goo.gl/FakeLinkA1",
            "javascript:alert(1)",
            "maps.app.goo.gl/FakeLinkA1",
            "not a link",
            "",
            %{"link" => "https://maps.app.goo.gl/FakeLinkA1"},
            nil
          ] do
        assert MapsLink.read(link) == {:error, :not_google}, inspect(link)
      end

      refute_received {:short_link_request, _, _}
    end
  end

  describe "short links" do
    test "follows the redirect to the full link and reads it, identifying the app" do
      FakeShortLink.start!(fn
        "/FakeLinkA1" ->
          FakeShortLink.redirect(
            "https://www.google.com/maps/dir/Ilha+Teste/-31,-21/@-30,-20,8z?entry=ttu&g_st=ic"
          )
      end)

      assert MapsLink.read("  https://maps.app.goo.gl/FakeLinkA1?g_st=ic \n") ==
               {:ok, [named("Ilha Teste"), at("-31,-21", -31.0, -21.0)]}

      assert_received {:short_link_request, "/FakeLinkA1", user_agent}
      assert user_agent =~ "overlander-hub"
    end

    test "follows short-link hops, relative ones too, up to three" do
      FakeShortLink.start!(fn
        "/HopOne" -> FakeShortLink.redirect("https://maps.app.goo.gl/HopTwo")
        "/HopTwo" -> FakeShortLink.redirect("/HopThree")
        "/HopThree" -> FakeShortLink.redirect("https://www.google.com.br/maps?q=-30.5,-20.25")
        "/Loop" <> n -> FakeShortLink.redirect("/Loop#{String.to_integer(n) + 1}")
      end)

      assert {:ok, [%{lat: -30.5}]} = MapsLink.read("https://maps.app.goo.gl/HopOne")
      assert MapsLink.read("https://maps.app.goo.gl/Loop1") == {:error, :unreadable}

      assert_received {:short_link_request, "/Loop1", _}
      assert_received {:short_link_request, "/Loop2", _}
      assert_received {:short_link_request, "/Loop3", _}
      refute_received {:short_link_request, "/Loop4", _}
    end

    test "refuses a redirect to anywhere but Google Maps over https, without following it" do
      FakeShortLink.start!(fn
        "/ToElsewhere" -> FakeShortLink.redirect("https://example.com/maps/dir/A/B")
        "/ToPlainHttp" -> FakeShortLink.redirect("http://www.google.com/maps/dir/A/B")
        "/ToLocal" -> FakeShortLink.redirect("http://127.0.0.1:9/internal")
        "/ToOtherScheme" -> FakeShortLink.redirect("file:///etc/passwd")
        "/ToProtocolRelative" -> FakeShortLink.redirect("//example.com/FakeLinkA1")
        "/ToGoogleNotMaps" -> FakeShortLink.redirect("https://www.google.com/url?q=x")
        "/ToLookAlike" -> FakeShortLink.redirect("https://www.google.com.br.example/maps/dir/A/B")
      end)

      for id <-
            ~w(ToElsewhere ToPlainHttp ToLocal ToOtherScheme ToProtocolRelative ToGoogleNotMaps
               ToLookAlike) do
        assert MapsLink.read("https://maps.app.goo.gl/" <> id) == {:error, :off_google}, id
      end
    end

    test "a link that is gone, a page instead of a redirect or a huge reply is unreadable" do
      FakeShortLink.start!(fn
        "/Gone" ->
          {404, [], "not found"}

        "/Page" ->
          {200, [{"content-type", "text/html"}], "<html></html>"}

        "/NoLocation" ->
          {302, [], ""}

        "/Huge" ->
          {302, [{"location", "https://maps.google.com/?q=x"}], String.duplicate("a", 200_000)}

        "/Down" ->
          {503, [], ""}
      end)

      for id <- ~w(Gone Page NoLocation Huge) do
        assert MapsLink.read("https://maps.app.goo.gl/" <> id) == {:error, :unreadable}, id
      end

      assert MapsLink.read("https://maps.app.goo.gl/Down") == {:error, :unavailable}
    end

    test "Google out of reach is unavailable" do
      # The test config points short links at a closed port.
      assert MapsLink.read("https://maps.app.goo.gl/FakeLinkA1") == {:error, :unavailable}
    end
  end

  describe "place/1" do
    # Own words: the search cache outlives each test.
    test "looks up points given by name with the address search; one it cannot find stays unplaced" do
      FakeNominatim.start!(fn
        "Ilhota Teste do Link" ->
          {200, Jason.encode!([FakeNominatim.place("Ilhota Teste, Oceano", "-30.5", "-20.25")])}

        _ ->
          {200, "[]"}
      end)

      points = [
        named("Ilhota Teste do Link"),
        at("-31,-21", -31.0, -21.0),
        named("Lugar Nenhum do Link")
      ]

      assert MapsLink.place(points) == [
               %{
                 name: "Ilhota Teste do Link",
                 lat: -30.5,
                 lon: -20.25,
                 found: "Ilhota Teste, Oceano"
               },
               at("-31,-21", -31.0, -21.0),
               named("Lugar Nenhum do Link")
             ]

      assert_received {:nominatim_request, "Ilhota Teste do Link", _, _}
      assert_received {:nominatim_request, "Lugar Nenhum do Link", _, _}
      refute_received {:nominatim_request, _, _, _}
    end
  end
end
