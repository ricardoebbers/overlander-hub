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
  """
  use GenServer

  alias Overlander.Config

  @user_agent ~c"overlander-hub (+https://github.com/ricardoebbers/overlander-hub)"
  @http_timeout_ms 10_000
  # One caller at a time (the `routes` queue runs one job), each waiting up to
  # the interval plus the HTTP timeout.
  @call_timeout_ms 30_000
  @max_points 2_000
  @max_body_bytes 1_000_000
  # Fits the legs' integer columns.
  @max_figure 100_000_000

  @type point :: [float()]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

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

  @impl true
  def init(:ok), do: {:ok, %{last_request: nil}}

  @impl true
  def handle_call({:route, path, service}, _from, state) do
    wait_for_turn(state.last_request, service.interval_ms)
    result = request(service.url, path)
    # Counted from the end of this request, as in PlaceSearch.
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

  defp request(url, path) do
    url =
      url <>
        "/route/v1/driving/" <> path <> "?overview=simplified&geometries=geojson"

    headers = [{~c"user-agent", @user_agent}, {~c"accept", ~c"application/json"}]

    http_options = [
      timeout: @http_timeout_ms,
      connect_timeout: @http_timeout_ms,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_options,
           body_format: :binary
         ) do
      {:ok, {{_version, 200, _reason}, _headers, body}} -> parse(body)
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
