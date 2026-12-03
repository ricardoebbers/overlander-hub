defmodule Overlander.FakeOverpass do
  @moduledoc """
  A local stand-in for the Overpass API's `/api/interpreter`, so tests never
  reach the real service. `start!/1` serves `reply` (a function of the query
  text returning `{status, body}`), points `:overpass_url` at it until the
  test ends, and sends `{:overpass_request, query, user_agent, monotonic_ms}`
  to the test process for every request. Tests that use it cannot be async.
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
    previous = Application.fetch_env!(:overlander, :overpass_url)
    Application.put_env(:overlander, :overpass_url, "http://127.0.0.1:#{port}/api/interpreter")
    on_exit(fn -> Application.put_env(:overlander, :overpass_url, previous) end)
    empty_cache()
  end

  # Answers cached by an earlier test would hide this test's fake.
  defp empty_cache do
    :ok = Supervisor.terminate_child(Overlander.Supervisor, Overlander.Trips.Overpass)
    {:ok, _pid} = Supervisor.restart_child(Overlander.Supervisor, Overlander.Trips.Overpass)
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
