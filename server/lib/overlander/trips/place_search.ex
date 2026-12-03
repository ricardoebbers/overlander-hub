defmodule Overlander.Trips.PlaceSearch do
  @moduledoc """
  Address search for trip stops (AD-03) through Nominatim. Every search goes
  through this one process, so its usage policy
  (https://operations.osmfoundation.org/policies/nominatim/) holds in one
  place: at most one request per second, a User-Agent naming the app, and a
  cache, so repeating a search never reaches the service again.

  Both sides are a trust boundary: the query must be 3 to 200 characters of
  text, and only places with a name and valid coordinates come back.
  """
  use GenServer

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
      GenServer.call(__MODULE__, {:search, query}, @call_timeout_ms)
    else
      false -> {:error, :invalid_query}
    end
  end

  @impl true
  def init(:ok), do: {:ok, %{last_request: nil, cache: %{}}}

  @impl true
  def handle_call({:search, query}, _from, state) do
    key = String.downcase(query)

    case Map.fetch(state.cache, key) do
      {:ok, places} ->
        {:reply, {:ok, places}, state}

      :error ->
        wait_for_turn(state.last_request)
        result = request(query)
        # Counted from the end of this request: a slow connect cannot bring the
        # next one to Nominatim less than a second after this one arrived.
        finished = System.monotonic_time(:millisecond)

        cache =
          case result do
            {:ok, places} -> cache_put(state.cache, key, places)
            _ -> state.cache
          end

        {:reply, result, %{state | last_request: finished, cache: cache}}
    end
  end

  defp wait_for_turn(nil), do: :ok

  defp wait_for_turn(last_request) do
    # A second between requests (the public services' policy); tests set none.
    interval_ms = Application.get_env(:overlander, :request_interval_ms, 1_000)
    wait = last_request + interval_ms - System.monotonic_time(:millisecond)
    if wait > 0, do: Process.sleep(wait)
    :ok
  end

  # The owner searches a handful of places per trip; starting over when full
  # keeps memory bounded without tracking ages.
  defp cache_put(cache, key, places) when map_size(cache) >= @max_cached, do: %{key => places}
  defp cache_put(cache, key, places), do: Map.put(cache, key, places)

  defp request(query) do
    url =
      Application.fetch_env!(:overlander, :nominatim_url) <>
        "?" <> URI.encode_query(q: query, format: "jsonv2", limit: @max_places)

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
end
