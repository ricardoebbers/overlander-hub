defmodule Overlander.Trips.Overpass do
  @moduledoc """
  OpenStreetMap data for planning a trip (#203) through the Overpass API
  (free, no key): the towns along a road and how many lodgings each has.
  Every query goes through this one process, so the public servers' usage
  policy (https://wiki.openstreetmap.org/wiki/Overpass_API#Public_Overpass_API_instances)
  holds in one place: one query at a time and a second between them, a
  server-side timeout on each, a User-Agent naming the app, and a cache, so
  planning the same road again never reaches the service. Queries stay small:
  a stretch of at most 150 points of the road, or at most 25 towns.

  Both sides are a trust boundary: only those inputs are asked about, and
  only towns with a name and valid coordinates, and as many whole lodging
  counts as towns asked, come back from a body of at most 5 MB. A reply with
  a `remark` (Overpass's way of saying the query ran out of time or memory,
  with partial data) counts as no answer.
  """
  use GenServer

  alias Overlander.Config

  @user_agent ~c"overlander-hub (+https://github.com/ricardoebbers/overlander-hub)"
  # Overpass stops the query after this; the HTTP wait is a little longer.
  @query_timeout_s 50
  @http_timeout_ms 60_000
  # A caller may wait for one query of another caller first.
  @call_timeout_ms 150_000
  @max_body_bytes 5_000_000
  @max_line_points 150
  @max_batch 25
  @max_towns 500
  @max_count 1_000_000
  @max_radius_m 20_000
  @max_cached 200

  # shortcut: villages are never asked for, revisit with #209
  @places ~w(city town)
  @lodgings ~w(hotel motel guest_house hostel apartment)

  @type town :: %{
          id: pos_integer(),
          name: String.t(),
          place: String.t(),
          lat: float(),
          lon: float()
        }

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  def max_line_points, do: @max_line_points
  def max_batch, do: @max_batch

  @doc """
  The towns (OSM `place=#{Enum.join(@places, "|")}` with a name) within
  `radius_m` metres of the line through `points` (2 to #{@max_line_points}
  `[lat, lon]` pairs).
  """
  @spec towns([[float()]], pos_integer()) :: {:ok, [town()]} | {:error, :unavailable}
  def towns([_, _ | _] = points, radius_m)
      when length(points) <= @max_line_points and radius_m in 1..@max_radius_m do
    line = Enum.map_join(points, ",", fn [lat, lon] -> "#{number(lat)},#{number(lon)}" end)

    query = """
    [out:json][timeout:#{@query_timeout_s}];
    node(around:#{radius_m},#{line})["place"~"^(#{Enum.join(@places, "|")})$"]["name"];
    out;
    """

    GenServer.call(__MODULE__, {:query, query, &parse_towns/1, service()}, @call_timeout_ms)
  end

  @doc """
  How many lodgings (OSM `tourism=#{Enum.join(@lodgings, "|")}`) lie within
  `radius_m` metres of each of `points` (1 to #{@max_batch}), in order.
  """
  @spec lodgings([%{lat: float(), lon: float()}], pos_integer()) ::
          {:ok, [non_neg_integer()]} | {:error, :unavailable}
  def lodgings([_ | _] = points, radius_m)
      when length(points) <= @max_batch and radius_m in 1..@max_radius_m do
    counts =
      Enum.map_join(points, "\n", fn %{lat: lat, lon: lon} ->
        ~s|nwr(around:#{radius_m},#{number(lat)},#{number(lon)})| <>
          ~s|["tourism"~"^(#{Enum.join(@lodgings, "|")})$"];out count;|
      end)

    query = "[out:json][timeout:#{@query_timeout_s}];\n" <> counts <> "\n"

    GenServer.call(
      __MODULE__,
      {:query, query, &parse_counts(&1, length(points)), service()},
      @call_timeout_ms
    )
  end

  defp number(value), do: :erlang.float_to_binary(value / 1, [:compact, decimals: 5])

  # Read by the caller, where a test may have set its own (Overlander.Config).
  defp service do
    %{
      url: Config.fetch!(:overpass_url),
      # A second between queries, as in PlaceSearch and RoadRoute (tests set none).
      interval_ms: Config.get(:request_interval_ms, 1_000)
    }
  end

  @impl true
  def init(:ok), do: {:ok, %{last_request: nil, cache: %{}}}

  @impl true
  def handle_call({:query, query, parse, service}, _from, state) do
    # Keyed by the URL too, which never changes outside tests: a test's own
    # fake is never answered from another's.
    key = {service.url, query}

    case Map.fetch(state.cache, key) do
      {:ok, result} ->
        {:reply, result, state}

      :error ->
        wait_for_turn(state.last_request, service.interval_ms)
        result = with {:ok, body} <- request(service.url, query), do: parse.(body)
        # Counted from the end of this query, as in PlaceSearch.
        finished = System.monotonic_time(:millisecond)

        cache =
          case result do
            {:ok, _} -> cache_put(state.cache, key, result)
            _ -> state.cache
          end

        {:reply, result, %{state | last_request: finished, cache: cache}}
    end
  end

  defp wait_for_turn(nil, _interval_ms), do: :ok

  defp wait_for_turn(last_request, interval_ms) do
    wait = last_request + interval_ms - System.monotonic_time(:millisecond)
    if wait > 0, do: Process.sleep(wait)
    :ok
  end

  # A plan asks a few dozen queries; starting over when full keeps memory
  # bounded without tracking ages, as in PlaceSearch.
  defp cache_put(cache, key, result) when map_size(cache) >= @max_cached, do: %{key => result}
  defp cache_put(cache, key, result), do: Map.put(cache, key, result)

  defp request(url, query) do
    url = String.to_charlist(url)
    headers = [{~c"user-agent", @user_agent}, {~c"accept", ~c"application/json"}]
    body = URI.encode_query(%{"data" => query})

    http_options = [
      timeout: @http_timeout_ms,
      connect_timeout: 10_000,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    case :httpc.request(
           :post,
           {url, headers, ~c"application/x-www-form-urlencoded", body},
           http_options,
           body_format: :binary
         ) do
      {:ok, {{_version, 200, _reason}, _headers, body}} when byte_size(body) <= @max_body_bytes ->
        {:ok, body}

      _other ->
        {:error, :unavailable}
    end
  end

  @doc false
  # Public for tests.
  def parse_towns(body) do
    with {:ok, elements} <- elements(body),
         true <- length(elements) <= @max_towns do
      {:ok, elements |> Enum.flat_map(&town/1) |> Enum.uniq_by(& &1.id)}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc false
  def parse_counts(body, expected) do
    with {:ok, elements} <- elements(body),
         counts = Enum.map(elements, &count/1),
         true <- length(counts) == expected and nil not in counts do
      {:ok, counts}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp elements(body) do
    case Jason.decode(body) do
      {:ok, %{"elements" => elements} = reply} when is_list(elements) ->
        if Map.has_key?(reply, "remark"), do: :error, else: {:ok, elements}

      _ ->
        :error
    end
  end

  defp town(%{
         "type" => "node",
         "id" => id,
         "lat" => lat,
         "lon" => lon,
         "tags" => %{"name" => name, "place" => place}
       })
       when is_integer(id) and id > 0 and is_binary(name) and place in @places do
    name = name |> String.trim() |> String.slice(0, 120) |> String.trim()

    if name != "" and on_earth?(lat, lon),
      do: [%{id: id, name: name, place: place, lat: lat / 1, lon: lon / 1}],
      else: []
  end

  defp town(_element), do: []

  defp on_earth?(lat, lon),
    do:
      is_number(lat) and is_number(lon) and lat >= -90 and lat <= 90 and lon >= -180 and
        lon <= 180

  defp count(%{"type" => "count", "tags" => %{"total" => total}}) when is_binary(total) do
    case Integer.parse(total) do
      {n, ""} when n >= 0 and n <= @max_count -> n
      _ -> nil
    end
  end

  defp count(_element), do: nil
end
