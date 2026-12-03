defmodule Overlander.Trips.PlaceSearchTest do
  # The search process and its config are shared, so these run one at a time.
  # Every test searches its own words: the cache outlives each test.
  use ExUnit.Case, async: false

  alias Overlander.FakeNominatim
  alias Overlander.Trips.PlaceSearch

  defp reply(results), do: fn _query -> {200, Jason.encode!(results)} end

  test "returns named places and identifies the app" do
    FakeNominatim.start!(
      reply([FakeNominatim.place("Ilha Teste, Oceano", "-30.5000000", "-20.25")])
    )

    assert {:ok, [%{name: "Ilha Teste, Oceano", lat: -30.5, lon: -20.25}]} =
             PlaceSearch.search("  Ilha   Teste ")

    assert_received {:nominatim_request, "Ilha Teste", user_agent, _at}
    assert user_agent =~ "overlander-hub"
    assert user_agent =~ "https://github.com/ricardoebbers/overlander-hub"
  end

  test "drops results without a name or valid coordinates, keeps at most five" do
    good = for i <- 1..7, do: FakeNominatim.place("Boia #{i}", "-31.#{i}", "-21")

    bad = [
      FakeNominatim.place("", "-31", "-21"),
      FakeNominatim.place("Fora do mapa", "-91", "-21"),
      FakeNominatim.place("Texto", "norte", "-21"),
      %{"display_name" => "Sem coordenadas"},
      %{"display_name" => 42, "lat" => "-31", "lon" => "-21"},
      "não é um lugar"
    ]

    FakeNominatim.start!(reply(bad ++ good))

    assert {:ok, places} = PlaceSearch.search("boias de teste")
    assert Enum.map(places, & &1.name) == ["Boia 1", "Boia 2", "Boia 3", "Boia 4", "Boia 5"]
  end

  test "answers a repeated search from the cache" do
    FakeNominatim.start!(reply([FakeNominatim.place("Farol Teste", "-32", "-22")]))

    assert {:ok, [_]} = PlaceSearch.search("Farol Teste")
    assert {:ok, [%{name: "Farol Teste"}]} = PlaceSearch.search("farol  teste")
    assert_received {:nominatim_request, "Farol Teste", _, _}
    refute_received {:nominatim_request, _, _, _}
  end

  test "sends at most one request per second" do
    Application.put_env(:overlander, :request_interval_ms, 1_000)
    on_exit(fn -> Application.put_env(:overlander, :request_interval_ms, 0) end)
    FakeNominatim.start!(reply([]))

    assert {:ok, []} = PlaceSearch.search("primeira busca de teste")
    assert {:ok, []} = PlaceSearch.search("segunda busca de teste")
    assert_received {:nominatim_request, "primeira busca de teste", _, first}
    assert_received {:nominatim_request, "segunda busca de teste", _, second}
    assert second - first >= 1_000
  end

  test "refuses empty, short, long or non-text queries without a request" do
    FakeNominatim.start!(reply([]))

    for query <- ["", "  ab  ", String.duplicate("a", 201), <<0xFF, 0xFE, 0xFD>>, nil, 123] do
      assert PlaceSearch.search(query) == {:error, :invalid_query}
    end

    refute_received {:nominatim_request, _, _, _}
  end

  test "reports the service as unavailable and does not cache the failure" do
    FakeNominatim.start!(fn _ -> {503, "busy"} end)
    assert PlaceSearch.search("porto de teste") == {:error, :unavailable}

    FakeNominatim.start!(fn _ -> {200, ~s({"error": "not a list"})} end)
    assert PlaceSearch.search("porto de teste") == {:error, :unavailable}

    FakeNominatim.start!(reply([FakeNominatim.place("Porto Teste", "-33", "-23")]))
    assert {:ok, [%{name: "Porto Teste"}]} = PlaceSearch.search("porto de teste")
  end

  describe "the name of the place at a point" do
    defp place_at(name),
      do: fn {:reverse, _lat, _lon} ->
        {200, Jason.encode!(FakeNominatim.place(name, "-30", "-20"))}
      end

    test "comes from Nominatim's reverse search, through the same rules and cache" do
      FakeNominatim.start!(place_at("Farol Teste, Oceano Atlântico"))

      assert PlaceSearch.reverse(-30.123456, -20.5) == {:ok, "Farol Teste, Oceano Atlântico"}
      assert_received {:nominatim_request, {:reverse, "-30.12346", "-20.5"}, user_agent, _}
      assert user_agent =~ "overlander-hub"

      # The same spot (to about a metre) is not asked again.
      assert PlaceSearch.reverse(-30.123459, -20.500001) == {:ok, "Farol Teste, Oceano Atlântico"}
      refute_received {:nominatim_request, _, _, _}
    end

    test "is none where Nominatim knows no place, and unavailable (not cached) on failure" do
      FakeNominatim.start!(fn _ -> {200, ~s({"error":"Unable to geocode"})} end)
      assert PlaceSearch.reverse(-40.5, -25.5) == {:error, :none}

      FakeNominatim.start!(fn _ -> {503, "busy"} end)
      assert PlaceSearch.reverse(-40.75, -25.75) == {:error, :unavailable}

      FakeNominatim.start!(place_at("Boia Teste"))
      assert PlaceSearch.reverse(-40.75, -25.75) == {:ok, "Boia Teste"}
    end

    test "refuses what is not a point on the map without a request" do
      FakeNominatim.start!(place_at("Nada"))

      for {lat, lon} <- [{-91.0, 0.0}, {0.0, 181.0}, {"-30", "-20"}, {nil, 1.0}] do
        assert PlaceSearch.reverse(lat, lon) == {:error, :invalid_point}
      end

      refute_received {:nominatim_request, _, _, _}
    end
  end
end
