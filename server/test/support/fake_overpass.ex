defmodule Overlander.FakeOverpass do
  @moduledoc """
  A local stand-in for the Overpass API's `/api/interpreter`, so tests never
  reach the real service. `start!/1` serves `reply` (a function of the query
  text returning `{status, body}`), points `:overpass_url` at it for the
  calling test and the processes it starts (`Overlander.Config`), and sends
  `{:overpass_request, query, user_agent, monotonic_ms}` to the test process
  for every request. Its answers are cached apart from any other fake's.
  """
  @behaviour Plug

  import ExUnit.Callbacks

  def start!(reply) do
    server =
      start_supervised!(
        Supervisor.child_spec(
          {Bandit,
           plug: {__MODULE__, {self(), reply}}, ip: :loopback, port: 0, startup_log: false},
          id: make_ref()
        )
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    Overlander.Config.put(:overpass_url, "http://127.0.0.1:#{port}/api/interpreter")
  end

  @doc """
  A 200 reply with these towns ({id, name, lat, lon}), as Overpass sends
  `out;`, each tagged `place=<place>`.
  """
  def towns(towns, place \\ "town") do
    elements =
      for {id, name, lat, lon} <- towns,
          do: %{
            "type" => "node",
            "id" => id,
            "lat" => lat,
            "lon" => lon,
            "tags" => %{"name" => name, "place" => place}
          }

    {200, Jason.encode!(%{"version" => 0.6, "elements" => elements})}
  end

  @doc "A 200 reply with these lodging counts, as Overpass sends `out count;`."
  def counts(counts) do
    elements =
      for total <- counts,
          do: %{
            "type" => "count",
            "id" => 0,
            "tags" => %{
              "nodes" => "#{total}",
              "ways" => "0",
              "relations" => "0",
              "total" => "#{total}"
            }
          }

    {200, Jason.encode!(%{"version" => 0.6, "elements" => elements})}
  end

  @doc """
  A 200 reply with these places ({id, lat, lon, tags}) as Overpass sends a
  night's lookup: nodes with their coordinates, `{:way, id, lat, lon, tags}`
  as a way with its centre.
  """
  def places(places) do
    elements =
      for place <- places do
        case place do
          {:way, id, lat, lon, tags} ->
            %{
              "type" => "way",
              "id" => id,
              "center" => %{"lat" => lat, "lon" => lon},
              "tags" => tags
            }

          {id, lat, lon, tags} ->
            %{"type" => "node", "id" => id, "lat" => lat, "lon" => lon, "tags" => tags}
        end
      end

    {200, Jason.encode!(%{"version" => 0.6, "elements" => elements})}
  end

  @doc "The points of each `around:` in a query, as [[lat, lon], ...] lists."
  def arounds(query) do
    for [_, numbers] <- Regex.scan(~r/around:\d+,([-0-9.,]+)\)/, query) do
      numbers
      |> String.split(",")
      |> Enum.map(&String.to_float(if String.contains?(&1, "."), do: &1, else: &1 <> ".0"))
      |> Enum.chunk_every(2)
    end
  end

  @doc """
  The points a dual-carriageway query asks about, in order, as [lat, lon]
  (each is in two `around:`, one per kind of road).
  """
  def points(query),
    do: query |> arounds() |> Enum.take_every(2) |> Enum.map(fn [point] -> point end)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, reply}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn, length: 10_000_000)
    %{"data" => query} = URI.decode_query(body)
    [user_agent] = Plug.Conn.get_req_header(conn, "user-agent")
    send(test, {:overpass_request, query, user_agent, System.monotonic_time(:millisecond)})
    {status, body} = reply.(query)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end
end
