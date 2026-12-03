defmodule Overlander.Trips.PlaceSearch do
  @moduledoc """
  Address search for trip stops (AD-03) through Nominatim. Every search goes
  through this one process, so its usage policy
  (https://operations.osmfoundation.org/policies/nominatim/) holds in one
  place: at most one request per second, a User-Agent naming the app, and a
  cache, so repeating a search never reaches the service again.

  Both sides are a trust boundary: the query must be 3 to 200 characters of
  text, and only places with a name and valid coordinates come back.

  `reverse/2` names the place at a point (a stop placed on the map or typed as
  coordinates, #205) through Nominatim's `/reverse`, beside `/search` on the
  same host, under the same policy and cache.
  """
  use GenServer

  alias Overlander.Config
  alias Overlander.Trips.Stop

  @user_agent ~c"overlander-hub (+https://github.com/ricardoebbers/overlander-hub)"
  @http_timeout_ms 5_000
  # A caller waits for the searches queued before it, each up to the interval
  # plus the HTTP timeout.
  @call_timeout_ms 20_000
  @max_places 5
  @max_cached 500

  @type place :: %{name: String.t(), lat: float(), lon: float()}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc "Up to #{@max_places} places matching `query`, best first."
  @spec search(term()) :: {:ok, [place()]} | {:error, :invalid_query | :unavailable}
  def search(query) do
    with true <- is_binary(query) and String.valid?(query),
         query = query |> String.split() |> Enum.join(" "),
         true <- String.length(query) in 3..200 do
      GenServer.call(__MODULE__, {:search, query, service()}, @call_timeout_ms)
    else
      false -> {:error, :invalid_query}
    end
  end

  @doc """
  The name of the place at `lat`, `lon` (Nominatim's address for it, e.g. a
  road and a town), `{:error, :none}` where it knows none (at sea).
  """
  @spec reverse(term(), term()) ::
          {:ok, String.t()} | {:error, :none | :invalid_point | :unavailable}
  def reverse(lat, lon)
      when is_float(lat) and is_float(lon) and lat >= -90 and lat <= 90 and lon >= -180 and
             lon <= 180 do
    # To about a metre: a marker dragged a hair asks nothing new.
    GenServer.call(
      __MODULE__,
      {:reverse, coordinate(lat), coordinate(lon), service()},
      @call_timeout_ms
    )
  end

  def reverse(_lat, _lon), do: {:error, :invalid_point}

  defp coordinate(value), do: :erlang.float_to_binary(value, [:compact, decimals: 5])

  # Read by the caller, where a test may have set its own (Overlander.Config).
  defp service do
    %{
      url: Config.fetch!(:nominatim_url),
      # A second between requests (the public services' policy); tests set none.
      interval_ms: Config.get(:request_interval_ms, 1_000)
    }
  end

  @impl true
  def init(:ok), do: {:ok, %{last_request: nil, cache: %{}}}

  @impl true
  def handle_call({:search, query, service}, _from, state),
    do: cached(state, String.downcase(query), service, fn -> request(service.url, query) end)

  def handle_call({:reverse, lat, lon, service}, _from, state),
    do:
      cached(state, {:reverse, lat, lon}, service, fn ->
        request_reverse(service.url, lat, lon)
      end)

  defp cached(state, key, service, request) do
    case Map.fetch(state.cache, key) do
      {:ok, result} ->
        {:reply, result, state}

      :error ->
        wait_for_turn(state.last_request, service.interval_ms)
        result = request.()
        # Counted from the end of this request: a slow connect cannot bring the
        # next one to Nominatim less than a second after this one arrived.
        finished = System.monotonic_time(:millisecond)

        # Answers are kept, failures asked again.
        cache =
          case result do
            {:error, :unavailable} -> state.cache
            answer -> cache_put(state.cache, key, answer)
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

  # The owner searches a handful of places per trip; starting over when full
  # keeps memory bounded without tracking ages.
  defp cache_put(cache, key, answer) when map_size(cache) >= @max_cached, do: %{key => answer}
  defp cache_put(cache, key, answer), do: Map.put(cache, key, answer)

  defp request(url, query) do
    url =
      url <>
        "?" <> URI.encode_query(q: query, format: "jsonv2", limit: @max_places)

    with {:ok, body} <- get(url), do: parse(body)
  end

  # `/reverse` beside the configured `/search`.
  defp request_reverse(url, lat, lon) do
    url =
      url
      |> URI.merge("reverse?" <> URI.encode_query(lat: lat, lon: lon, format: "jsonv2"))
      |> URI.to_string()

    with {:ok, body} <- get(url), do: parse_reverse(body)
  end

  defp get(url) do
    headers = [{~c"user-agent", @user_agent}, {~c"accept", ~c"application/json"}]

    http_options = [
      timeout: @http_timeout_ms,
      connect_timeout: @http_timeout_ms,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_options,
           body_format: :binary
         ) do
      {:ok, {{_version, 200, _reason}, _headers, body}} -> {:ok, body}
      _other -> {:error, :unavailable}
    end
  end

  defp parse(body) do
    case Jason.decode(body) do
      {:ok, results} when is_list(results) ->
        {:ok, results |> Enum.flat_map(&place/1) |> Enum.take(@max_places)}

      _ ->
        {:error, :unavailable}
    end
  end

  defp place(%{"display_name" => name, "lat" => lat, "lon" => lon})
       when is_binary(name) and is_binary(lat) and is_binary(lon) do
    name = name |> String.trim() |> String.slice(0, 200)

    case Stop.parse_coordinates(lat <> ", " <> lon) do
      {:ok, {lat, lon}} when name != "" -> [%{name: name, lat: lat, lon: lon}]
      _ -> []
    end
  end

  defp place(_result), do: []

  defp parse_reverse(body) do
    case Jason.decode(body) do
      {:ok, %{"display_name" => _} = result} ->
        case place(result) do
          [%{name: name}] -> {:ok, name}
          [] -> {:error, :none}
        end

      {:ok, %{"error" => _}} ->
        {:error, :none}

      _ ->
        {:error, :unavailable}
    end
  end
end
