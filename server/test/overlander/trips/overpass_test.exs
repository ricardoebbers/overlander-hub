defmodule Overlander.Trips.OverpassTest do
  # The Overpass process and its config are shared, so these run one at a time;
  # each fake starts it again with an empty cache.
  use ExUnit.Case, async: false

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

  test "counts lodgings for a batch of towns in one query, in order" do
    FakeOverpass.start!(fn _query -> FakeOverpass.counts([3, 0]) end)
    points = [%{lat: -30.02, lon: -20.0}, %{lat: -30.02, lon: -21.0}]

    assert Overpass.lodgings(points, 3_000) == {:ok, [3, 0]}
    assert_received {:overpass_request, query, _user_agent, _at}
    assert FakeOverpass.arounds(query) == [[[-30.02, -20.0]], [[-30.02, -21.0]]]
    assert query =~ ~s|["tourism"~"^(hotel\|motel\|guest_house\|hostel\|apartment)$"];out count;|
  end

  test "an answer is cached: the same query never reaches the service again" do
    FakeOverpass.start!(fn _query -> FakeOverpass.towns([]) end)
    assert Overpass.towns(road(2), 5_000) == {:ok, []}
    assert Overpass.towns(road(2), 5_000) == {:ok, []}
    assert_received {:overpass_request, _, _, _}
    refute_received {:overpass_request, _, _, _}
  end

  test "queries are a second apart" do
    previous = Application.get_env(:overlander, :request_interval_ms)
    Application.put_env(:overlander, :request_interval_ms, 1_000)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:overlander, :request_interval_ms, previous),
        else: Application.delete_env(:overlander, :request_interval_ms)
    end)

    FakeOverpass.start!(fn _query -> FakeOverpass.towns([]) end)
    {:ok, _} = Overpass.towns(road(3), 5_000)
    {:ok, _} = Overpass.towns(road(4), 5_000)
    assert_received {:overpass_request, _, _, first}
    assert_received {:overpass_request, _, _, second}
    assert second - first >= 1_000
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

    Application.put_env(:overlander, :overpass_url, "http://127.0.0.1:9/api/interpreter")
    assert Overpass.towns(road(9), 5_000) == {:error, :unavailable}
  end

  test "refuses a reply with too many towns" do
    many = for id <- 1..501, do: {id, "Vila #{id}", -30.0, -20.0}
    assert Overpass.parse_towns(elem(FakeOverpass.towns(many), 1)) == {:error, :unavailable}

    assert {:ok, [_ | _]} =
             Overpass.parse_towns(elem(FakeOverpass.towns(Enum.take(many, 500)), 1))
  end
end
