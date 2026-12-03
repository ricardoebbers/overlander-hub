defmodule Overlander.Trips.RoadRouteTest do
  # The route process and its config are shared, so these run one at a time.
  use ExUnit.Case, async: false

  alias Overlander.FakeOsrm
  alias Overlander.Trips.RoadRoute

  # Made-up stops in open ocean.
  @stops [%{lat: -30.5, lon: -20.25}, %{lat: -31.123456789, lon: -21.0}]
  @line [[-30.5, -20.25], [-30.8, -20.6], [-31.12346, -21.0]]

  test "returns the road as [lat, lon] points and identifies the app" do
    FakeOsrm.start!(fn _ ->
      FakeOsrm.route([[-30.5, -20.25], [-30.8, -20.6], [-31.123456, -21]])
    end)

    assert RoadRoute.route(@stops) == {:ok, @line}

    assert_received {:osrm_request, "-20.25,-30.5;-21.0,-31.123457", query, user_agent, _at}
    assert query == %{"overview" => "simplified", "geometries" => "geojson"}
    assert user_agent =~ "overlander-hub"
    assert user_agent =~ "https://github.com/ricardoebbers/overlander-hub"
  end

  test "the same stops make the same key; fewer than two make none" do
    assert RoadRoute.key(@stops) == RoadRoute.key(Enum.map(@stops, &Map.put(&1, :name, "x")))
    refute RoadRoute.key(@stops) == RoadRoute.key(Enum.reverse(@stops))
    assert RoadRoute.key(Enum.take(@stops, 1)) == nil
    assert RoadRoute.key([]) == nil
  end

  test "OSRM's answer that there is no road is told apart from an outage" do
    FakeOsrm.start!(fn _ -> {400, ~s({"code":"NoRoute","message":"Impossible route"})} end)
    assert RoadRoute.route(@stops) == {:error, :no_route}

    for reply <- [{503, "busy"}, {400, "not json"}, FakeOsrm.route([[-30.5, -20.25]])] do
      FakeOsrm.start!(fn _ -> reply end)
      assert RoadRoute.route(@stops) == {:error, :unavailable}
    end

    Application.put_env(:overlander, :osrm_url, "http://127.0.0.1:9")
    assert RoadRoute.route(@stops) == {:error, :unavailable}
  end

  test "refuses a reply that is not a line of 2 to 2,000 valid points" do
    too_long = for i <- 1..2_001, do: [-30 - i / 10_000, -20.0]
    {200, body} = FakeOsrm.route(@line)

    too_big =
      String.replace(body, ~s("code"), ~s("padding":"#{String.duplicate("x", 1_000_000)}","code"))

    bad = [
      FakeOsrm.route([[-30.5, -20.25]]),
      FakeOsrm.route(too_long),
      FakeOsrm.route([[-30.5, -20.25], [-91.0, -20.0]]),
      FakeOsrm.route([[-30.5, -20.25], [-30.0, 181.0]]),
      {200, ~s({"code":"Ok","routes":[{"geometry":{"coordinates":[[1,2],["3",4]]}}]})},
      {200, ~s({"code":"Ok","routes":[{"geometry":{"coordinates":[[1,2],[3,4,5]]}}]})},
      {200, ~s({"code":"Ok","routes":[]})},
      {200, ~s({"code":"NoRoute"})},
      {200, "[]"},
      {200, too_big}
    ]

    # Checked without a request each: requests are a second apart.
    for {200, body} <- bad, do: assert(RoadRoute.parse(body) == {:error, :unavailable})

    {200, longest} = FakeOsrm.route(Enum.take(too_long, 2_000))
    assert {:ok, line} = RoadRoute.parse(longest)
    assert length(line) == 2_000
  end

  test "sends at most one request per second" do
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@line) end)

    assert {:ok, _} = RoadRoute.route(@stops)
    assert {:ok, _} = RoadRoute.route(Enum.reverse(@stops))
    assert_received {:osrm_request, _, _, _, first}
    assert_received {:osrm_request, _, _, _, second}
    assert second - first >= 1_000
  end
end
