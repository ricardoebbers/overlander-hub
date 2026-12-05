defmodule Overlander.Trips.OverpassTest do
  use ExUnit.Case, async: true

  alias Overlander.Config
  alias Overlander.FakeOverpass
  alias Overlander.Trips.Overpass

  # A made-up road in open ocean; each test uses its own points, so the
  # process's cache never answers for another test.
  defp road(n), do: [[-30.0, -20.0 - n / 1000], [-30.0, -21.0 - n / 1000]]

  test "asks for the towns near a road, identifies the app and keeps only named towns" do
    FakeOverpass.start!(fn _query ->
      {200,
       Jason.encode!(%{
         "elements" => [
           %{
             "type" => "node",
             "id" => 1,
             "lat" => -30.01,
             "lon" => -20.5,
             "tags" => %{"name" => "  Vila Teste  ", "place" => "town"}
           },
           # Not a town, no name, a bad coordinate, a repeat: left out.
           %{
             "type" => "node",
             "id" => 2,
             "lat" => -30.0,
             "lon" => -20.6,
             "tags" => %{"name" => "X", "place" => "hamlet"}
           },
           %{
             "type" => "node",
             "id" => 3,
             "lat" => -30.0,
             "lon" => -20.7,
             "tags" => %{"place" => "town"}
           },
           %{
             "type" => "node",
             "id" => 4,
             "lat" => -91,
             "lon" => -20.7,
             "tags" => %{"name" => "Y", "place" => "city"}
           },
           %{
             "type" => "node",
             "id" => 1,
             "lat" => -30.01,
             "lon" => -20.5,
             "tags" => %{"name" => "Vila Teste", "place" => "town"}
           }
         ]
       })}
    end)

    assert Overpass.towns(road(1), 5_000) ==
             {:ok, [%{id: 1, name: "Vila Teste", place: "town", lat: -30.01, lon: -20.5}]}

    assert_received {:overpass_request, query, user_agent, _at}
    assert query =~ "[out:json][timeout:50]"

    assert query =~
             ~s|node(around:5000,-30.0,-20.001,-30.0,-21.001)["place"~"^(city\|town)$"]["name"]|

    assert user_agent =~ "overlander-hub"
    assert user_agent =~ "https://github.com/ricardoebbers/overlander-hub"
  end

  test "asks for villages along a shorter stretch, and keeps only villages (#209)" do
    FakeOverpass.start!(fn _query ->
      FakeOverpass.towns([{7, "Aldeia Teste", -30.01, -20.5}], "village")
    end)

    assert Overpass.villages(road(10), 5_000) ==
             {:ok, [%{id: 7, name: "Aldeia Teste", place: "village", lat: -30.01, lon: -20.5}]}

    assert_received {:overpass_request, query, _user_agent, _at}
    assert query =~ ~s|node(around:5000,-30.0,-20.01,-30.0,-21.01)["place"~"^(village)$"]["name"]|

    # A town in a reply to a village query, or a village in one to a town
    # query, is not what was asked for.
    assert Overpass.parse_towns(elem(FakeOverpass.towns([{8, "Vila Teste", -30.0, -20.0}]), 1), [
             "village"
           ]) == {:ok, []}

    assert Overpass.parse_towns(
             elem(FakeOverpass.towns([{8, "Aldeia Teste", -30.0, -20.0}], "village"), 1)
           ) == {:ok, []}

    # At most 20 points of road a query.
    long = for i <- 0..20, do: [-30.0, -20.0 - i / 10]
    assert_raise FunctionClauseError, fn -> Overpass.villages(long, 5_000) end
  end

  test "counts lodgings for a batch of towns in one query, in order" do
    FakeOverpass.start!(fn _query -> FakeOverpass.counts([3, 0]) end)
    points = [%{lat: -30.02, lon: -20.0}, %{lat: -30.02, lon: -21.0}]

    assert Overpass.lodgings(points, 3_000) == {:ok, [3, 0]}
    assert_received {:overpass_request, query, _user_agent, _at}
    assert FakeOverpass.arounds(query) == [[[-30.02, -20.0]], [[-30.02, -21.0]]]
    assert query =~ ~s|["tourism"~"^(hotel\|motel\|guest_house\|hostel\|apartment)$"];out count;|
  end

  test "asks whether a dual carriageway passes each point of a road, in one query, in order (#208)" do
    FakeOverpass.start!(fn _query -> FakeOverpass.counts([2, 0, 1]) end)
    points = [[-30.04, -20.0], [-30.04, -20.1], [-30.04, -20.2]]

    assert Overpass.dual_carriageways(points, 10) == {:ok, [true, false, true]}
    assert_received {:overpass_request, query, _user_agent, _at}
    assert query =~ "[out:json][timeout:50]"
    assert FakeOverpass.points(query) == points

    # A motorway unless mapped two-way; a trunk road only mapped one-way.
    assert query =~
             ~s|(way(around:10,-30.04,-20.0)["highway"="motorway"]["oneway"!="no"];| <>
               ~s|way(around:10,-30.04,-20.0)["highway"="trunk"]["oneway"~"^(yes\|true\|1\|-1)$"];);out count;|

    # One count per point, each a whole number, or no answer.
    for reply <- [
          FakeOverpass.counts([1, 2]),
          {200, ~s({"elements":[{"type":"count","tags":{"total":"x"}}]})},
          {200, Jason.encode!(%{"elements" => [], "remark" => "runtime error: Query timed out"})}
        ] do
      assert Overpass.parse_dual(elem(reply, 1), 3) == {:error, :unavailable}
    end

    # At most 150 points a query.
    long = for i <- 0..150, do: [-30.0, -20.0 - i / 100]
    assert_raise FunctionClauseError, fn -> Overpass.dual_carriageways(long, 10) end
  end

  test "an answer is cached: the same query never reaches the service again" do
    FakeOverpass.start!(fn _query -> FakeOverpass.towns([]) end)
    assert Overpass.towns(road(2), 5_000) == {:ok, []}
    assert Overpass.towns(road(2), 5_000) == {:ok, []}
    assert_received {:overpass_request, _, _, _}
    refute_received {:overpass_request, _, _, _}
  end

  test "queries are a second apart" do
    # A second in production; a tenth here proves the same wait.
    Config.put(:request_interval_ms, 100)
    FakeOverpass.start!(fn _query -> FakeOverpass.towns([]) end)
    {:ok, _} = Overpass.towns(road(3), 5_000)
    {:ok, _} = Overpass.towns(road(4), 5_000)
    assert_received {:overpass_request, _, _, first}
    assert_received {:overpass_request, _, _, second}
    assert second - first >= 100
  end

  test "an outage, a partial answer or a reply that fails the checks is no answer" do
    points = [%{lat: -30.03, lon: -20.0}]

    for {n, reply} <- [
          {5, {429, "rate limited"}},
          {6, {504, "gateway timeout"}},
          {7, {200, "not json"}},
          # Overpass ran out of time: whatever came is partial.
          {8,
           {200, Jason.encode!(%{"elements" => [], "remark" => "runtime error: Query timed out"})}}
        ] do
      FakeOverpass.start!(fn _ -> reply end)
      assert Overpass.towns(road(n), 5_000) == {:error, :unavailable}
    end

    for reply <- [
          FakeOverpass.counts([1, 2]),
          FakeOverpass.counts([]),
          {200, ~s({"elements":[{"type":"count","tags":{"total":"-1"}}]})},
          {200, ~s({"elements":[{"type":"count","tags":{"total":"many"}}]})}
        ] do
      FakeOverpass.start!(fn _ -> reply end)
      assert Overpass.lodgings(points, 3_000) == {:error, :unavailable}
    end

    Config.put(:overpass_url, "http://127.0.0.1:9/api/interpreter")
    assert Overpass.towns(road(9), 5_000) == {:error, :unavailable}
  end

  @radii %{stay: 5_000, supermarket: 6_000, help: 10_000}

  test "asks for a night's stays, supermarkets and help in one query and keeps what is usable" do
    FakeOverpass.start!(fn _query ->
      FakeOverpass.places([
        {1, -30.5, -20.5,
         %{"tourism" => "hotel", "name" => " Hotel Teste ", "pets" => "yes", "phone" => "+00 1"}},
        {:way, 2, -30.51, -20.5,
         %{"tourism" => "guest_house", "name" => "Pousada Teste", "dog" => "yes"}},
        {3, -30.5, -20.51, %{"shop" => "supermarket", "name" => "Mercado Teste"}},
        # Help with no name goes by its operator; a number of another form is left out.
        {4, -30.52, -20.5,
         %{"amenity" => "charging_station", "operator" => "Rede Teste", "opening_hours" => "24/7"}},
        {:way, 5, -30.53, -20.5,
         %{"amenity" => "hospital", "name" => "Hospital Teste", "phone" => "+00 2; +00 3"}},
        {6, -30.5, -20.52,
         %{"shop" => "pet", "name" => "Pet Teste", "phone" => "javascript:alert(1)"}},
        {7, -30.5, -20.53, %{"amenity" => "veterinary", "name" => "Vet Teste"}},
        {8, -30.5, -20.54, %{"shop" => "car_repair", "name" => "Oficina Teste"}},
        # No name, another kind, bad coordinates, a repeat: left out.
        {9, -30.5, -20.5, %{"tourism" => "hotel"}},
        {10, -30.5, -20.5, %{"amenity" => "bench", "name" => "Banco"}},
        {11, -91, -20.5, %{"tourism" => "motel", "name" => "Motel Longe"}},
        {1, -30.5, -20.5, %{"tourism" => "hotel", "name" => "Hotel Teste"}}
      ])
    end)

    assert {:ok, places} = Overpass.night_places(%{lat: -30.5, lon: -20.5}, @radii)

    assert Enum.map(places, &{&1.id, &1.kind, &1.name, &1.phone, &1.pets, &1.open_24h}) == [
             {"node/1", "stay", "Hotel Teste", "+00 1", true, false},
             {"way/2", "stay", "Pousada Teste", nil, true, false},
             {"node/3", "supermarket", "Mercado Teste", nil, false, false},
             {"node/4", "charger", "Rede Teste", nil, false, true},
             {"way/5", "hospital", "Hospital Teste", "+00 2", false, false},
             {"node/6", "pet_shop", "Pet Teste", nil, false, false},
             {"node/7", "vet", "Vet Teste", nil, false, false},
             {"node/8", "garage", "Oficina Teste", nil, false, false}
           ]

    assert %{lat: -30.51, lon: -20.5} = Enum.find(places, &(&1.id == "way/2"))

    assert_received {:overpass_request, query, _user_agent, _at}
    assert query =~ "[out:json][timeout:50]"

    assert query =~
             ~s|nwr(around:5000,-30.5,-20.5)["tourism"~"^(hotel\|motel\|guest_house)$"]["name"];|

    assert query =~ ~s|nwr(around:6000,-30.5,-20.5)["shop"="supermarket"]["name"];|

    assert query =~
             ~s|nwr(around:10000,-30.5,-20.5)["amenity"~"^(charging_station\|hospital\|veterinary)$"];|

    assert query =~ ~s|nwr(around:10000,-30.5,-20.5)["shop"~"^(car_repair\|pet)$"];|
    assert query =~ "way.found;\nout tags center;"
  end

  test "a night's places are not kept: asking again reads OSM again" do
    FakeOverpass.start!(fn _query -> FakeOverpass.places([]) end)
    assert Overpass.night_places(%{lat: -30.7, lon: -20.5}, @radii) == {:ok, []}
    assert Overpass.night_places(%{lat: -30.7, lon: -20.5}, @radii) == {:ok, []}
    assert_received {:overpass_request, _, _, _}
    assert_received {:overpass_request, _, _, _}
  end

  test "a night's lookup without a centre for a way, too many places or a partial answer" do
    way = %{"type" => "way", "id" => 1, "tags" => %{"tourism" => "hotel", "name" => "X"}}
    body = Jason.encode!(%{"elements" => [way]})
    assert Overpass.parse_night(body) == {:ok, []}

    many = for id <- 1..10_001, do: {id, -30.5, -20.5, %{"tourism" => "hotel", "name" => "H"}}
    assert Overpass.parse_night(elem(FakeOverpass.places(many), 1)) == {:error, :unavailable}

    partial = Jason.encode!(%{"elements" => [], "remark" => "runtime error: Query timed out"})
    assert Overpass.parse_night(partial) == {:error, :unavailable}

    FakeOverpass.start!(fn _ -> {504, "gateway timeout"} end)
    assert Overpass.night_places(%{lat: -30.6, lon: -20.5}, @radii) == {:error, :unavailable}
  end

  test "refuses a reply with too many towns" do
    many = for id <- 1..501, do: {id, "Vila #{id}", -30.0, -20.0}
    assert Overpass.parse_towns(elem(FakeOverpass.towns(many), 1)) == {:error, :unavailable}

    assert {:ok, [_ | _]} =
             Overpass.parse_towns(elem(FakeOverpass.towns(Enum.take(many, 500)), 1))
  end
end
