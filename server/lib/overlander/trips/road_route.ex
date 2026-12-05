defmodule Overlander.Trips.RoadRoute do
  @moduledoc """
  The road between a leg's stops (#145), from the public OSRM demo server
  (car profile, no key). Every request goes through this one process, so its
  usage policy (https://github.com/Project-OSRM/osrm-backend/wiki/Demo-server)
  holds in one place: at most one request per second and a User-Agent naming
  the app. Asking only when a leg's stops change, and never again for stops
  whose route is known, is `Overlander.Trips.RouteLeg`'s part.

  The reply is a trust boundary: only a line of 2 to 2,000 points with valid
  coordinates and the route's distance and duration (#112), whole numbers of
  metres and seconds up to 100,000 km and about three years, from a body of at
  most 1 MB, come back. OSRM's simplified overview keeps a long leg's line
  short.

  `routes/1` asks the same server for a planned trip's road (#203): OSRM's
  route through the owner's points and up to three alternatives, each with
  its steps, so `Overlander.Trips.Planner` can weigh their roads. A reply
  with steps is large (one per turn, each with its intersections), so it
  travels as an encoded polyline and is checked under its own, larger bounds:
  at most 20 MB, 10,000 points and 50,000 steps per route.

  `there_and_back/1` asks its table service for the drives between a planned
  road and the towns along it (#210): up to 50 pairs of points a request,
  their distance and time each way, no line.
  """
  use GenServer

  alias Overlander.Config

  @user_agent ~c"overlander-hub (+https://github.com/ricardoebbers/overlander-hub)"
  @http_timeout_ms 10_000
  # One leg at a time (the `routes` queue runs one job), but a planned trip's
  # request (up to the interval, its HTTP and connect timeouts) may be ahead.
  @call_timeout_ms 100_000
  @max_points 2_000
  @max_body_bytes 1_000_000
  # Fits the legs' integer columns.
  @max_figure 100_000_000

  # A planned trip's road (#203): origin, up to 10 via points, destination.
  @max_plan_points 12
  @max_alternatives 3
  @plan_http_timeout_ms 60_000
  # A leg's request may be ahead of it in the queue.
  @plan_call_timeout_ms 120_000
  @max_plan_body_bytes 20_000_000
  @max_plan_line_points 10_000
  @max_plan_steps 50_000

  # The drives between a planned road and its towns (#210): this many pairs
  # are 100 points in one table request, OSRM's default `--max-table-size`.
  @max_pairs 50
  # A road point is placed on a road heading within this many degrees of the
  # direction of travel, so not on the other side of a dual carriageway.
  @bearing_range 90

  @type point :: [float()]

  @typedoc """
  A step of a planned trip's road: its length and time, its road numbers as
  OSRM names them (several joined by ";") and the road classes at its
  intersections ("motorway", "toll", ...).
  """
  @type step :: %{
          metres: float(),
          seconds: float(),
          ref: String.t() | nil,
          classes: [String.t()]
        }

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc "The most points `routes/1` takes: origin, via points and destination."
  def max_plan_points, do: @max_plan_points

  @doc "The most pairs `there_and_back/1` takes."
  def max_pairs, do: @max_pairs

  @doc """
  What identifies the route between `stops` (in order): the same key, the
  same request to OSRM. Nil for fewer than two stops.
  """
  @spec key([%{lat: float(), lon: float()}]) :: String.t() | nil
  def key([_, _ | _] = stops),
    do: :sha256 |> :crypto.hash(path(stops)) |> Base.encode16(case: :lower)

  def key(_stops), do: nil

  @doc """
  The road through `stops` (two or more, in order): its `line` as `[lat, lon]`
  points, its length in `metres` and its driving time in `seconds`.
  `{:error, :no_route}` is OSRM's answer for these stops (no road reaches a
  stop, too many stops); `{:error, :unavailable}` is anything worth asking
  again later (network, refusal, overload, a reply that fails the checks).
  """
  @spec route([%{lat: float(), lon: float()}]) ::
          {:ok, %{line: [point()], metres: non_neg_integer(), seconds: non_neg_integer()}}
          | {:error, :no_route | :unavailable}
  def route([_, _ | _] = stops),
    do: GenServer.call(__MODULE__, {:route, path(stops), service()}, @call_timeout_ms)

  # Read by the caller, where a test may have set its own (Overlander.Config).
  defp service do
    %{
      url: Config.fetch!(:osrm_url),
      # A second between requests (the public services' policy); tests set none.
      interval_ms: Config.get(:request_interval_ms, 1_000)
    }
  end

  @doc """
  The roads OSRM offers through `points` (2 to #{@max_plan_points}, in order):
  its route first, then up to #{@max_alternatives} alternatives (OSRM offers
  them only between two points). Each has its `line`, `metres`, `seconds` and
  `steps` in order. Errors as for `route/1`.
  """
  @spec routes([%{lat: float(), lon: float()}]) ::
          {:ok,
           [
             %{
               line: [point()],
               metres: non_neg_integer(),
               seconds: non_neg_integer(),
               steps: [step()]
             }
           ]}
          | {:error, :no_route | :unavailable}
  def routes([_, _ | _] = points) when length(points) <= @max_plan_points,
    do: GenServer.call(__MODULE__, {:routes, path(points), service()}, @plan_call_timeout_ms)

  @doc """
  The drive from each `from` to its `to` and back, for 1 to #{@max_pairs}
  pairs `{from, bearing, to}` of `[lat, lon]` points, in one request to
  OSRM's table service. `bearing` is the direction of travel at `from`
  (whole degrees from north, or nil): OSRM places `from` on a road heading
  within #{@bearing_range}° of it. Per pair `{{metres, seconds} there,
  {metres, seconds} back}` in whole numbers, or nil when OSRM finds no road
  one way or the other. Never a straight-line figure. Errors as for
  `route/1`: `{:error, :no_route}` is OSRM refusing the table (a point it
  cannot place on a road).
  """
  @spec there_and_back([{point(), non_neg_integer() | nil, point()}]) ::
          {:ok,
           [
             {{non_neg_integer(), non_neg_integer()}, {non_neg_integer(), non_neg_integer()}}
             | nil
           ]}
          | {:error, :no_route | :unavailable}
  def there_and_back([_ | _] = pairs) when length(pairs) <= @max_pairs do
    points = for {from, _, to} <- pairs, [lat, lon] <- [from, to], do: %{lat: lat, lon: lon}

    bearings =
      Enum.map_join(pairs, ";", fn
        {_from, nil, _to} -> ";"
        {_from, bearing, _to} -> "#{bearing},#{@bearing_range};"
      end)

    GenServer.call(
      __MODULE__,
      {:table, path(points), bearings, length(pairs), service()},
      @plan_call_timeout_ms
    )
  end

  @impl true
  def init(:ok), do: {:ok, %{last_request: nil}}

  @impl true
  def handle_call({:route, path, service}, _from, state) do
    wait_for_turn(state.last_request, service.interval_ms)

    result =
      request(
        service.url,
        "route",
        path <> "?overview=simplified&geometries=geojson",
        @http_timeout_ms,
        &parse/1
      )

    # Counted from the end of this request, as in PlaceSearch.
    {:reply, result, %{state | last_request: System.monotonic_time(:millisecond)}}
  end

  def handle_call({:routes, path, service}, _from, state) do
    wait_for_turn(state.last_request, service.interval_ms)

    result =
      request(
        service.url,
        "route",
        path <>
          "?alternatives=#{@max_alternatives}&steps=true&overview=simplified&geometries=polyline",
        @plan_http_timeout_ms,
        &parse_routes/1
      )

    {:reply, result, %{state | last_request: System.monotonic_time(:millisecond)}}
  end

  def handle_call({:table, path, bearings, pairs, service}, _from, state) do
    wait_for_turn(state.last_request, service.interval_ms)

    result =
      request(
        service.url,
        "table",
        path <> "?annotations=distance,duration&bearings=" <> bearings,
        @plan_http_timeout_ms,
        &parse_table(&1, pairs)
      )

    {:reply, result, %{state | last_request: System.monotonic_time(:millisecond)}}
  end

  defp wait_for_turn(nil, _interval_ms), do: :ok

  defp wait_for_turn(last_request, interval_ms) do
    wait = last_request + interval_ms - System.monotonic_time(:millisecond)
    if wait > 0, do: Process.sleep(wait)
    :ok
  end

  # "lon,lat;lon,lat", as OSRM takes coordinates.
  defp path(stops), do: Enum.map_join(stops, ";", &"#{number(&1.lon)},#{number(&1.lat)}")

  defp number(value), do: :erlang.float_to_binary(value / 1, [:compact, decimals: 6])

  defp request(url, service, path_and_query, timeout, parse) do
    url = url <> "/" <> service <> "/v1/driving/" <> path_and_query

    headers = [{~c"user-agent", @user_agent}, {~c"accept", ~c"application/json"}]

    http_options = [
      timeout: timeout,
      connect_timeout: @http_timeout_ms,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_options,
           body_format: :binary
         ) do
      {:ok, {{_version, 200, _reason}, _headers, body}} -> parse.(body)
      {:ok, {{_version, 400, _reason}, _headers, body}} -> refusal(body)
      _other -> {:error, :unavailable}
    end
  end

  @doc false
  # Public for tests: the reply's checks, without a request a second apart.
  def parse(body) when byte_size(body) <= @max_body_bytes do
    with {:ok, %{"code" => "Ok", "routes" => [route | _]}} <- Jason.decode(body),
         %{"geometry" => geometry, "distance" => metres, "duration" => seconds} <- route,
         true <- figure?(metres) and figure?(seconds),
         %{"coordinates" => [_, _ | _] = coordinates} when length(coordinates) <= @max_points <-
           geometry,
         line = Enum.map(coordinates, &point/1),
         false <- nil in line do
      {:ok, %{line: line, metres: round(metres), seconds: round(seconds)}}
    else
      _ -> {:error, :unavailable}
    end
  end

  def parse(_body), do: {:error, :unavailable}

  @doc false
  # Public for tests: a planned trip's reply. Every route must pass, or none does.
  def parse_routes(body) when byte_size(body) <= @max_plan_body_bytes do
    with {:ok, %{"code" => "Ok", "routes" => [_ | _] = routes}} <- Jason.decode(body),
         parsed = routes |> Enum.take(@max_alternatives + 1) |> Enum.map(&plan_route/1),
         false <- :error in parsed do
      {:ok, parsed}
    else
      _ -> {:error, :unavailable}
    end
  end

  def parse_routes(_body), do: {:error, :unavailable}

  @doc false
  # Public for tests: a table reply for `pairs` pairs of points, each pair's
  # two points in a row. Both matrices must be whole and every figure valid.
  def parse_table(body, pairs) when byte_size(body) <= @max_body_bytes do
    size = 2 * pairs

    with {:ok, %{"code" => "Ok", "distances" => distances, "durations" => durations}} <-
           Jason.decode(body),
         true <- matrix?(distances, size) and matrix?(durations, size) do
      {distances, durations} = {rows(distances), rows(durations)}

      {:ok,
       for i <- 0..(pairs - 1)//1 do
         there = cell(distances, durations, 2 * i, 2 * i + 1)
         back = cell(distances, durations, 2 * i + 1, 2 * i)
         if there && back, do: {there, back}
       end}
    else
      _ -> {:error, :unavailable}
    end
  end

  def parse_table(_body, _pairs), do: {:error, :unavailable}

  # `size` rows of `size` figures each, nil where OSRM found no road.
  defp matrix?(rows, size) when is_list(rows) and length(rows) == size do
    Enum.all?(rows, fn row ->
      is_list(row) and length(row) == size and Enum.all?(row, &(&1 == nil or figure?(&1)))
    end)
  end

  defp matrix?(_rows, _size), do: false

  defp rows(matrix), do: matrix |> Enum.map(&List.to_tuple/1) |> List.to_tuple()

  defp cell(distances, durations, from, to) do
    case {elem(elem(distances, from), to), elem(elem(durations, from), to)} do
      {metres, seconds} when is_number(metres) and is_number(seconds) ->
        {round(metres), round(seconds)}

      _no_road ->
        nil
    end
  end

  defp plan_route(%{"geometry" => geometry, "distance" => metres, "duration" => seconds} = route)
       when is_binary(geometry) and byte_size(geometry) <= @max_plan_line_points * 12 do
    with true <- figure?(metres) and figure?(seconds),
         {:ok, [_, _ | _] = line} when length(line) <= @max_plan_line_points <-
           polyline(geometry),
         {:ok, steps} <- steps(route["legs"]) do
      %{line: line, metres: round(metres), seconds: round(seconds), steps: steps}
    else
      _ -> :error
    end
  end

  defp plan_route(_route), do: :error

  defp steps([_ | _] = legs) do
    if Enum.all?(legs, &match?(%{"steps" => steps} when is_list(steps), &1)) do
      steps = for %{"steps" => steps} <- legs, step <- steps, do: step(step)

      if length(steps) <= @max_plan_steps and :error not in steps,
        do: {:ok, steps},
        else: :error
    else
      :error
    end
  end

  defp steps(_legs), do: :error

  defp step(%{"distance" => metres, "duration" => seconds} = step) do
    with true <- figure?(metres) and figure?(seconds),
         {:ok, ref} <- ref(step["ref"]),
         {:ok, classes} <- classes(step["intersections"]) do
      %{metres: metres / 1, seconds: seconds / 1, ref: ref, classes: classes}
    else
      _ -> :error
    end
  end

  defp step(_step), do: :error

  defp ref(nil), do: {:ok, nil}
  defp ref(ref) when is_binary(ref) and byte_size(ref) <= 200, do: {:ok, ref}
  defp ref(_ref), do: :error

  # The classes of the step's intersections, once each.
  defp classes(nil), do: {:ok, []}

  defp classes(intersections) when is_list(intersections) do
    classes =
      for %{"classes" => classes} when is_list(classes) <- intersections,
          class <- classes,
          do: class

    if Enum.all?(classes, &(is_binary(&1) and byte_size(&1) <= 40)),
      do: {:ok, Enum.uniq(classes)},
      else: :error
  end

  defp classes(_intersections), do: :error

  # Google's encoded polyline (precision 5, latitude first), as OSRM's
  # `geometries=polyline` sends a line.
  defp polyline(text) do
    with {:ok, values} <- varints(text, []),
         0 <- rem(length(values), 2) do
      line =
        values
        |> Enum.chunk_every(2)
        |> Enum.scan(fn [dlat, dlon], [lat, lon] -> [lat + dlat, lon + dlon] end)
        |> Enum.map(fn [lat, lon] -> point([lon / 100_000, lat / 100_000]) end)

      if nil in line, do: :error, else: {:ok, line}
    else
      _ -> :error
    end
  end

  defp varints(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp varints(text, acc) do
    case varint(text, 0, 0) do
      {:ok, value, rest} -> varints(rest, [value | acc])
      :error -> :error
    end
  end

  defp varint(<<byte, rest::binary>>, shift, result) when byte in 63..126 and shift <= 30 do
    chunk = byte - 63
    result = Bitwise.bor(result, Bitwise.bsl(Bitwise.band(chunk, 0x1F), shift))

    cond do
      chunk >= 0x20 -> varint(rest, shift + 5, result)
      Bitwise.band(result, 1) == 1 -> {:ok, Bitwise.bnot(Bitwise.bsr(result, 1)), rest}
      true -> {:ok, Bitwise.bsr(result, 1), rest}
    end
  end

  defp varint(_text, _shift, _result), do: :error

  defp figure?(value), do: is_number(value) and value >= 0 and value <= @max_figure

  # OSRM answers a request it cannot route with 400 and a code (NoRoute,
  # NoSegment, TooBig...): the same stops get the same answer.
  defp refusal(body) do
    case Jason.decode(body) do
      {:ok, %{"code" => code}} when is_binary(code) -> {:error, :no_route}
      _ -> {:error, :unavailable}
    end
  end

  # GeoJSON order is [lon, lat]; rounded to 5 decimals (about 1 m).
  defp point([lon, lat])
       when is_number(lat) and is_number(lon) and lat >= -90 and lat <= 90 and lon >= -180 and
              lon <= 180,
       do: [Float.round(lat / 1, 5), Float.round(lon / 1, 5)]

  defp point(_coordinate), do: nil
end
