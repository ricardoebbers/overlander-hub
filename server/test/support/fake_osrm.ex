defmodule Overlander.FakeOsrm do
  @moduledoc """
  A local stand-in for OSRM's `/route/v1/driving/<coordinates>`, so tests
  never reach the real service. `start!/1` serves `reply` (a function of the
  coordinates text returning `{status, body}`), points `:osrm_url` at it until
  the test ends, and sends `{:osrm_request, coordinates, query, user_agent,
  monotonic_ms}` to the test process for every request. Tests that use it
  cannot be async.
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
    previous = Application.fetch_env!(:overlander, :osrm_url)
    Application.put_env(:overlander, :osrm_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:overlander, :osrm_url, previous) end)
  end

  @doc "A 200 reply whose route follows `points` ([lat, lon] pairs), as OSRM sends it."
  def route(points) do
    coordinates = Enum.map(points, fn [lat, lon] -> [lon, lat] end)

    body = %{
      "code" => "Ok",
      "routes" => [
        %{
          "geometry" => %{"type" => "LineString", "coordinates" => coordinates},
          "distance" => 1000.0,
          "duration" => 60.0
        }
      ],
      "waypoints" => []
    }

    {200, Jason.encode!(body)}
  end

  @doc """
  A 200 reply to a planned trip's request (#203): each route a map of its
  `points` ([lat, lon] pairs, sent as an encoded polyline), `metres`,
  `seconds` and `steps` (maps of `metres`, `seconds`, and optionally `ref`
  and `classes`), all in one leg.
  """
  def routes(routes) do
    body = %{
      "code" => "Ok",
      "routes" =>
        for route <- routes do
          %{
            "geometry" => polyline(route.points),
            "distance" => route.metres,
            "duration" => route.seconds,
            "legs" => [
              %{
                "distance" => route.metres,
                "duration" => route.seconds,
                "steps" =>
                  for step <- route.steps do
                    %{
                      "distance" => step.metres,
                      "duration" => step.seconds,
                      "name" => "",
                      "mode" => "driving",
                      "intersections" => [%{"classes" => step[:classes] || []}]
                    }
                    |> then(&if(step[:ref], do: Map.put(&1, "ref", step.ref), else: &1))
                  end
              }
            ]
          }
        end,
      "waypoints" => []
    }

    {200, Jason.encode!(body)}
  end

  @doc "Google's encoded polyline (precision 5) of [lat, lon] points."
  def polyline(points) do
    points
    |> Enum.map(fn [lat, lon] -> [round(lat * 100_000), round(lon * 100_000)] end)
    |> Enum.map_reduce([0, 0], fn [lat, lon], [plat, plon] ->
      {encode(lat - plat) <> encode(lon - plon), [lat, lon]}
    end)
    |> elem(0)
    |> Enum.join()
  end

  defp encode(value) do
    value = if value < 0, do: Bitwise.bnot(Bitwise.bsl(value, 1)), else: Bitwise.bsl(value, 1)
    chunks(value, "")
  end

  defp chunks(value, acc) when value >= 0x20,
    do:
      chunks(
        Bitwise.bsr(value, 5),
        acc <> <<Bitwise.bor(Bitwise.band(value, 0x1F), 0x20) + 63>>
      )

  defp chunks(value, acc), do: acc <> <<value + 63>>

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, reply}) do
    conn = Plug.Conn.fetch_query_params(conn)
    ["route", "v1", "driving", coordinates] = conn.path_info
    [user_agent] = Plug.Conn.get_req_header(conn, "user-agent")

    send(
      test,
      {:osrm_request, coordinates, conn.query_params, user_agent,
       System.monotonic_time(:millisecond)}
    )

    {status, body} = reply.(coordinates)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end
end
