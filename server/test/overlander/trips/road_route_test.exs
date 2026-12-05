defmodule Overlander.Trips.RoadRouteTest do
  use ExUnit.Case, async: true

  alias Overlander.Config
  alias Overlander.FakeOsrm
  alias Overlander.Trips.RoadRoute

  # Made-up stops in open ocean.
  @stops [%{lat: -30.5, lon: -20.25}, %{lat: -31.123456789, lon: -21.0}]
  @line [[-30.5, -20.25], [-30.8, -20.6], [-31.12346, -21.0]]

  test "returns the road as [lat, lon] points with its distance and time, and identifies the app" do
    FakeOsrm.start!(fn _ ->
      FakeOsrm.route([[-30.5, -20.25], [-30.8, -20.6], [-31.123456, -21]])
    end)

    # FakeOsrm.route/1 answers 1000.0 m and 60.0 s, from the same reply.
    assert RoadRoute.route(@stops) == {:ok, %{line: @line, metres: 1000, seconds: 60}}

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

    Config.put(:osrm_url, "http://127.0.0.1:9")
    assert RoadRoute.route(@stops) == {:error, :unavailable}
  end

  test "refuses a reply that is not a line of 2 to 2,000 valid points with its figures" do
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
      {200, too_big},
      {200, ~s({"code":"Ok","routes":[{"geometry":{"coordinates":[[1,2],[3,4]]}}]})},
      figures(~s("distance":-1.0), ~s("duration":60.0)),
      figures(~s("distance":1000.0), ~s("duration":"60")),
      figures(~s("distance":1.0e9), ~s("duration":60.0)),
      figures(~s("distance":1000.0), ~s("duration":null))
    ]

    # Checked without a request each: requests are a second apart.
    for {200, body} <- bad, do: assert(RoadRoute.parse(body) == {:error, :unavailable})

    {200, longest} = FakeOsrm.route(Enum.take(too_long, 2_000))
    assert {:ok, %{line: line}} = RoadRoute.parse(longest)
    assert length(line) == 2_000

    # Whole metres and seconds.
    {200, body} = figures(~s("distance":1234.6), ~s("duration":59.4))
    assert {:ok, %{metres: 1235, seconds: 59}} = RoadRoute.parse(body)
  end

  defp figures(distance, duration) do
    {200, body} = FakeOsrm.route(@line)

    {200,
     body
     |> String.replace(~r/"distance":[^,}]+/, distance)
     |> String.replace(~r/"duration":[^,}]+/, duration)}
  end

  test "sends at most one request per second" do
    # A second in production; a tenth here proves the same wait.
    Config.put(:request_interval_ms, 100)
    FakeOsrm.start!(fn _ -> FakeOsrm.route(@line) end)

    assert {:ok, _} = RoadRoute.route(@stops)
    assert {:ok, _} = RoadRoute.route(Enum.reverse(@stops))
    assert_received {:osrm_request, _, _, _, first}
    assert_received {:osrm_request, _, _, _, second}
    assert second - first >= 100
  end

  describe "a planned trip's roads (#203)" do
    @plan_line [[-30.0, -20.0], [-30.0, -20.5], [-30.12345, -21.0]]

    defp plan_route(overrides \\ %{}) do
      Map.merge(
        %{
          points: @plan_line,
          metres: 200_000.4,
          seconds: 14_400.0,
          steps: [
            %{metres: 100_000.0, seconds: 7_200.0, ref: "BR-000;XX-1", classes: ["toll"]},
            %{metres: 100_000.4, seconds: 7_200.0}
          ]
        },
        overrides
      )
    end

    test "asks for alternatives with their steps and reads each route's line, figures and steps" do
      FakeOsrm.start!(fn _ ->
        FakeOsrm.routes([plan_route(), plan_route(%{seconds: 15_000.0})])
      end)

      assert {:ok, [first, second]} = RoadRoute.routes(@stops)
      assert first.line == @plan_line
      assert {first.metres, first.seconds, second.seconds} == {200_000, 14_400, 15_000}

      assert first.steps == [
               %{metres: 100_000.0, seconds: 7_200.0, ref: "BR-000;XX-1", classes: ["toll"]},
               %{metres: 100_000.4, seconds: 7_200.0, ref: nil, classes: []}
             ]

      assert_received {:osrm_request, "-20.25,-30.5;-21.0,-31.123457", query, user_agent, _at}

      assert query == %{
               "alternatives" => "3",
               "steps" => "true",
               "overview" => "simplified",
               "geometries" => "polyline"
             }

      assert user_agent =~ "overlander-hub"
    end

    test "takes the origin, up to 10 via points and the destination" do
      FakeOsrm.start!(fn _ -> FakeOsrm.routes([plan_route()]) end)
      twelve = for i <- 1..12, do: %{lat: -30.0, lon: -20.0 - i / 10}
      assert {:ok, [_]} = RoadRoute.routes(twelve)

      assert_raise FunctionClauseError, fn ->
        RoadRoute.routes([%{lat: -30.0, lon: -19.0} | twelve])
      end
    end

    test "refuses a reply whose routes fail the checks" do
      {200, good} = FakeOsrm.routes([plan_route()])
      assert {:ok, [_]} = RoadRoute.parse_routes(good)
      encoded = FakeOsrm.polyline(@plan_line)

      bad = [
        FakeOsrm.routes([plan_route(%{points: [[-30.0, -20.0]]})]),
        FakeOsrm.routes([plan_route(%{points: [[-30.0, -20.0], [-91.0, -20.0]]})]),
        FakeOsrm.routes([plan_route(%{metres: -1})]),
        FakeOsrm.routes([plan_route(), plan_route(%{seconds: "slow"})]),
        FakeOsrm.routes([plan_route(%{steps: [%{metres: -1.0, seconds: 1.0}]})]),
        FakeOsrm.routes([plan_route(%{steps: [%{metres: 1.0, seconds: 1.0, ref: 12}]})]),
        FakeOsrm.routes([plan_route(%{steps: [%{metres: 1.0, seconds: 1.0, classes: [1]}]})]),
        # A broken polyline, a reply without legs, no route at all.
        {200, String.replace(good, encoded, "~~~")},
        {200, String.replace(good, ~s("legs"), ~s("other"))},
        {200, ~s({"code":"Ok","routes":[]})}
      ]

      for {200, body} <- bad, do: assert(RoadRoute.parse_routes(body) == {:error, :unavailable})
    end

    test "OSRM's refusal is told apart from an outage" do
      FakeOsrm.start!(fn _ -> {400, ~s({"code":"NoRoute"})} end)
      assert RoadRoute.routes(@stops) == {:error, :no_route}
      FakeOsrm.start!(fn _ -> {503, "busy"} end)
      assert RoadRoute.routes(@stops) == {:error, :unavailable}
    end
  end

  describe "the drives between a planned road and its towns (#210)" do
    # A point on the road heading west, and a town off it; then one whose
    # direction is not known.
    @pairs [
      {[-30.0, -21.0], 270, [-30.01, -21.0]},
      {[-30.0, -22.0], nil, [-30.01, -22.0]}
    ]

    test "asks the table service once for every pair, there and back" do
      FakeOsrm.start!(fn _ -> {503, "not a route"} end, fn coordinates ->
        FakeOsrm.table(coordinates, fn [from_lat, from_lon], [to_lat, to_lon] ->
          cond do
            from_lon != to_lon -> {100_000, 3_600}
            from_lon == -21.0 -> {1_000, 60}
            # The second town is behind a one-way street: longer back.
            from_lat > to_lat -> {1_500.4, 100.6}
            true -> {2_000, 150}
          end
        end)
      end)

      assert RoadRoute.there_and_back(@pairs) ==
               {:ok, [{{1_000, 60}, {1_000, 60}}, {{1_500, 101}, {2_000, 150}}]}

      assert_received {:osrm_request, "-21.0,-30.0;-21.0,-30.01;-22.0,-30.0;-22.0,-30.01", query,
                       user_agent, _at}

      # The road point only on a road heading west, give or take 90°.
      assert query == %{"annotations" => "distance,duration", "bearings" => "270,90;;;"}
      assert user_agent =~ "overlander-hub"
    end

    test "a pair OSRM finds no road for, one way or the other, has no figures" do
      FakeOsrm.start!(fn _ -> {503, "not a route"} end, fn coordinates ->
        FakeOsrm.table(coordinates, fn [from_lat, from_lon], [to_lat, _] ->
          if from_lon == -22.0 and from_lat < to_lat, do: nil, else: {1_000, 60}
        end)
      end)

      assert RoadRoute.there_and_back(@pairs) == {:ok, [{{1_000, 60}, {1_000, 60}}, nil]}
    end

    test "takes 1 to 50 pairs" do
      FakeOsrm.start!(fn _ -> {503, "not a route"} end)
      fifty = for i <- 1..50, do: {[-30.0, -20.0 - i / 10], 270, [-30.01, -20.0 - i / 10]}
      assert {:ok, drives} = RoadRoute.there_and_back(fifty)
      assert length(drives) == 50
      assert_raise FunctionClauseError, fn -> RoadRoute.there_and_back([hd(fifty) | fifty]) end
    end

    test "refuses a reply that is not a whole table of valid figures" do
      coordinates = "-21.0,-30.0;-21.0,-30.01"
      table = &elem(FakeOsrm.table(coordinates, fn _, _ -> &1 end), 1)
      good = table.({1_000, 60})
      assert {:ok, [_]} = RoadRoute.parse_table(good, 1)

      bad = [
        # Another size than asked for.
        {good, 2},
        {table.({-1, 60}), 1},
        {table.({1_000, 100_000_001}), 1},
        {String.replace(table.({1_000, 7}), "7.0", ~s("slow")), 1},
        {String.replace(good, ~s("durations"), ~s("other")), 1},
        {~s({"code":"NoTable"}), 1},
        {String.duplicate(" ", 1_000_001) <> good, 1}
      ]

      for {body, pairs} <- bad,
          do: assert(RoadRoute.parse_table(body, pairs) == {:error, :unavailable})
    end

    test "OSRM's refusal and an outage are errors" do
      FakeOsrm.start!(fn _ -> {503, "not a route"} end, fn _ -> {400, ~s({"code":"TooBig"})} end)
      assert RoadRoute.there_and_back(@pairs) == {:error, :no_route}
      FakeOsrm.start!(fn _ -> {503, "not a route"} end, fn _ -> {503, "busy"} end)
      assert RoadRoute.there_and_back(@pairs) == {:error, :unavailable}
    end
  end
end
