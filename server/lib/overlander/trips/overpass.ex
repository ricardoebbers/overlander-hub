defmodule Overlander.Trips.Overpass do
  @moduledoc """
  OpenStreetMap data for planning a trip through the Overpass API (free, no
  key): the towns along a road, the villages along a stretch of it where no
  town fits a day (#209), how many lodgings each has (#203), where the road
  runs on two separate carriageways (#208), and the stays, supermarkets and
  help around the town a night is spent in (#204).
  Every query goes through this one process, so the public servers' usage
  policy (https://wiki.openstreetmap.org/wiki/Overpass_API#Public_Overpass_API_instances)
  holds in one place: one query at a time and a second between them, a
  server-side timeout on each, a User-Agent naming the app, and a cache, so
  planning the same road again never reaches the service (a night's places,
  possibly thousands and asked for by a click, are not kept). Queries stay small:
  a stretch of at most 150 points of the road (20 for villages), at most 25 towns, at
  most 150 points of the road each looked at within a few metres, or one
  night's town within 20 km.

  Both sides are a trust boundary: only those inputs are asked about, and
  only towns with a name and valid coordinates, as many whole lodging counts
  as towns asked (or points, for the carriageways), and at most 10,000 places of the kinds asked with a name
  and valid coordinates (a phone number only in the form a contact takes)
  come back from a body of at most 5 MB. A reply with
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
  # Villages are many more than towns: a shorter stretch (about 100 km of
  # road, some 1,500 km² within the query's reach) keeps a reply under
  # @max_towns even where there is a village every 3 km².
  # shortcut: a denser stretch's reply is refused and reads as Overpass not answering, revisit with #242
  @max_village_points 20
  @max_batch 25
  @max_towns 500
  @max_count 1_000_000
  @max_radius_m 20_000
  @max_cached 200
  @max_places 10_000

  @places ~w(city town)
  # Asked for only along a stretch of the road where no town fits a day (#209).
  @villages ~w(village)
  @lodgings ~w(hotel motel guest_house hostel apartment)
  # A night's stays and the help around it (#204), the help by its contact kind.
  @stays ~w(hotel motel guest_house)
  @help %{
    {"amenity", "veterinary"} => "vet",
    {"amenity", "hospital"} => "hospital",
    {"amenity", "charging_station"} => "charger",
    {"shop", "pet"} => "pet_shop",
    {"shop", "car_repair"} => "garage"
  }

  @type place :: %{
          id: String.t(),
          kind: String.t(),
          name: String.t(),
          lat: float(),
          lon: float(),
          phone: String.t() | nil,
          pets: boolean(),
          open_24h: boolean()
        }

  @type town :: %{
          id: pos_integer(),
          name: String.t(),
          place: String.t(),
          lat: float(),
          lon: float()
        }

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  def max_line_points, do: @max_line_points
  def max_village_points, do: @max_village_points
  def max_batch, do: @max_batch

  @doc """
  The towns (OSM `place=#{Enum.join(@places, "|")}` with a name) within
  `radius_m` metres of the line through `points` (2 to #{@max_line_points}
  `[lat, lon]` pairs).
  """
  @spec towns([[float()]], pos_integer()) :: {:ok, [town()]} | {:error, :unavailable}
  def towns(points, radius_m), do: near(points, radius_m, @places)

  @doc """
  The villages (OSM `place=#{Enum.join(@villages, "|")}` with a name) near
  the line through `points` (2 to #{@max_village_points}), as `towns/2` gives
  towns.
  """
  @spec villages([[float()]], pos_integer()) :: {:ok, [town()]} | {:error, :unavailable}
  def villages(points, radius_m) when length(points) <= @max_village_points,
    do: near(points, radius_m, @villages)

  defp near([_, _ | _] = points, radius_m, kinds)
       when length(points) <= @max_line_points and radius_m in 1..@max_radius_m do
    line = Enum.map_join(points, ",", fn [lat, lon] -> "#{number(lat)},#{number(lon)}" end)

    query = """
    [out:json][timeout:#{@query_timeout_s}];
    node(around:#{radius_m},#{line})["place"~"^(#{Enum.join(kinds, "|")})$"]["name"];
    out;
    """

    GenServer.call(
      __MODULE__,
      {:query, query, &parse_towns(&1, kinds), service()},
      @call_timeout_ms
    )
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

  @doc """
  Whether a dual carriageway passes within `radius_m` metres of each of
  `points` (1 to #{@max_line_points} `[lat, lon]` pairs), in order (#208).
  OpenStreetMap maps each carriageway of a road with two as a one-way way of
  its own, so a dual carriageway is a way tagged `highway=motorway` not
  mapped two-way (one-way is implied there) or `highway=trunk` mapped
  one-way.
  """
  @spec dual_carriageways([[float()]], pos_integer()) ::
          {:ok, [boolean()]} | {:error, :unavailable}
  def dual_carriageways([_ | _] = points, radius_m)
      when length(points) <= @max_line_points and radius_m in 1..@max_radius_m do
    counts =
      Enum.map_join(points, "\n", fn [lat, lon] ->
        around = "around:#{radius_m},#{number(lat)},#{number(lon)}"

        ~s|(way(#{around})["highway"="motorway"]["oneway"!="no"];| <>
          ~s|way(#{around})["highway"="trunk"]["oneway"~"^(yes\|true\|1\|-1)$"];);out count;|
      end)

    query = "[out:json][timeout:#{@query_timeout_s}];\n" <> counts <> "\n"

    GenServer.call(
      __MODULE__,
      {:query, query, &parse_dual(&1, length(points)), service()},
      @call_timeout_ms
    )
  end

  @doc """
  The places around a night's town (#204): stays (OSM
  `tourism=#{Enum.join(@stays, "|")}`, kind `"stay"`) within `radii.stay`
  metres, supermarkets (`"supermarket"`) within `radii.supermarket`, and
  help within `radii.help`, of the contact kinds
  #{@help |> Map.values() |> Enum.sort() |> Enum.join(", ")}. A place has
  `pets` when tagged `pets=yes` or `dog=yes`, and is `open_24h` when its
  opening hours are `24/7`. Help without a name goes by its brand or operator.
  """
  @spec night_places(%{lat: float(), lon: float()}, %{
          stay: pos_integer(),
          supermarket: pos_integer(),
          help: pos_integer()
        }) :: {:ok, [place()]} | {:error, :unavailable}
  def night_places(%{lat: lat, lon: lon}, %{stay: stay, supermarket: market, help: help})
      when stay in 1..@max_radius_m and market in 1..@max_radius_m and
             help in 1..@max_radius_m do
    at = "#{number(lat)},#{number(lon)}"

    {amenities, shops} =
      @help |> Map.keys() |> Enum.sort() |> Enum.split_with(&(elem(&1, 0) == "amenity"))

    values = fn keys -> Enum.map_join(keys, "|", &elem(&1, 1)) end

    # Ways and relations need only their centre, not their outline.
    query = """
    [out:json][timeout:#{@query_timeout_s}];
    (
    nwr(around:#{stay},#{at})["tourism"~"^(#{Enum.join(@stays, "|")})$"]["name"];
    nwr(around:#{market},#{at})["shop"="supermarket"]["name"];
    nwr(around:#{help},#{at})["amenity"~"^(#{values.(amenities)})$"];
    nwr(around:#{help},#{at})["shop"~"^(#{values.(shops)})$"];
    )->.found;
    node.found;
    out;
    way.found;
    out tags center;
    relation.found;
    out tags center;
    """

    GenServer.call(__MODULE__, {:uncached, query, &parse_night/1, service()}, @call_timeout_ms)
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
        {result, state} = ask(service, query, parse, state)

        cache =
          case result do
            {:ok, _} -> cache_put(state.cache, key, result)
            _ -> state.cache
          end

        {:reply, result, %{state | cache: cache}}
    end
  end

  # A night's places can be thousands and are asked for by the owner's click,
  # one night at a time, so they are not kept: asking again reads OSM again.
  def handle_call({:uncached, query, parse, service}, _from, state) do
    {result, state} = ask(service, query, parse, state)
    {:reply, result, state}
  end

  defp ask(service, query, parse, state) do
    wait_for_turn(state.last_request, service.interval_ms)
    result = with {:ok, body} <- request(service.url, query), do: parse.(body)
    # Counted from the end of this query, as in PlaceSearch.
    {result, %{state | last_request: System.monotonic_time(:millisecond)}}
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
  # Public for tests. Only places of the kinds asked for are kept.
  def parse_towns(body, kinds \\ @places) do
    with {:ok, elements} <- elements(body),
         true <- length(elements) <= @max_towns do
      {:ok, elements |> Enum.flat_map(&town(&1, kinds)) |> Enum.uniq_by(& &1.id)}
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

  @doc false
  # One count per point: a point with a way counted is on a dual carriageway.
  def parse_dual(body, expected) do
    with {:ok, counts} <- parse_counts(body, expected), do: {:ok, Enum.map(counts, &(&1 > 0))}
  end

  @doc false
  def parse_night(body) do
    with {:ok, elements} <- elements(body),
         true <- length(elements) <= @max_places do
      {:ok, elements |> Enum.flat_map(&night_place/1) |> Enum.uniq_by(& &1.id)}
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

  defp town(
         %{
           "type" => "node",
           "id" => id,
           "lat" => lat,
           "lon" => lon,
           "tags" => %{"name" => name, "place" => place}
         },
         kinds
       )
       when is_integer(id) and id > 0 and is_binary(name) do
    name = name |> String.trim() |> String.slice(0, 120) |> String.trim()

    if name != "" and place in kinds and on_earth?(lat, lon),
      do: [%{id: id, name: name, place: place, lat: lat / 1, lon: lon / 1}],
      else: []
  end

  defp town(_element, _kinds), do: []

  defp night_place(%{"type" => type, "id" => id, "tags" => %{} = tags} = element)
       when type in ~w(node way relation) and is_integer(id) and id > 0 do
    kind = night_kind(tags)
    name = kind && night_name(kind, tags)
    {lat, lon} = centre(element)

    if name && on_earth?(lat, lon) do
      place = %{id: "#{type}/#{id}", kind: kind, name: name, lat: lat / 1, lon: lon / 1}
      [Map.merge(place, details(tags))]
    else
      []
    end
  end

  defp night_place(_element), do: []

  # A node's point, or the centre `out center` gives a way or a relation.
  defp centre(%{"lat" => lat, "lon" => lon}), do: {lat, lon}
  defp centre(%{"center" => %{"lat" => lat, "lon" => lon}}), do: {lat, lon}
  defp centre(_element), do: {nil, nil}

  # Only help goes by a brand or operator: stays and supermarkets are asked with a name.
  defp night_name(kind, tags) when kind in ["stay", "supermarket"], do: text(tags["name"])

  defp night_name(_help, tags),
    do: text(tags["name"]) || text(tags["brand"]) || text(tags["operator"])

  defp details(tags),
    do: %{
      phone: phone(tags["phone"] || tags["contact:phone"]),
      pets: tags["pets"] == "yes" or tags["dog"] == "yes",
      open_24h: tags["opening_hours"] == "24/7"
    }

  defp night_kind(%{"tourism" => tourism}) when tourism in @stays, do: "stay"
  defp night_kind(%{"shop" => "supermarket"}), do: "supermarket"

  defp night_kind(tags),
    do: @help[{"amenity", tags["amenity"]}] || @help[{"shop", tags["shop"]}]

  defp text(value) when is_binary(value) do
    value = value |> String.trim() |> String.slice(0, 120) |> String.trim()
    if value != "", do: value
  end

  defp text(_value), do: nil

  # The first of several numbers, if it is one a contact takes (`Contact.validate_phone/1`).
  defp phone(value) when is_binary(value) do
    first = value |> String.split(";") |> hd() |> String.trim()
    if first =~ ~r/^\+?[0-9 ().-]{3,30}$/, do: first
  end

  defp phone(_value), do: nil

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
