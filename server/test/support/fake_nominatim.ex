defmodule Overlander.FakeNominatim do
  @moduledoc """
  A local stand-in for Nominatim's `/search` and `/reverse`, so tests never
  reach the real service. `start!/1` serves `reply` (a function of the query
  string, or of `{:reverse, lat, lon}` as sent, returning `{status, body}`),
  points `:nominatim_url` at it until the test ends, and
  sends `{:nominatim_request, query, user_agent, monotonic_ms}` to the test
  process for every request. Tests that use it cannot be async.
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
    previous = Application.fetch_env!(:overlander, :nominatim_url)
    Application.put_env(:overlander, :nominatim_url, "http://127.0.0.1:#{port}/search")
    on_exit(fn -> Application.put_env(:overlander, :nominatim_url, previous) end)
  end

  @doc "A Nominatim result as the service returns it (coordinates are strings)."
  def place(name, lat, lon),
    do: %{"place_id" => 1, "display_name" => name, "lat" => lat, "lon" => lon}

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, reply}) do
    conn = Plug.Conn.fetch_query_params(conn)

    query =
      if conn.path_info == ["reverse"],
        do: {:reverse, conn.query_params["lat"], conn.query_params["lon"]},
        else: conn.query_params["q"]

    [user_agent] = Plug.Conn.get_req_header(conn, "user-agent")
    send(test, {:nominatim_request, query, user_agent, System.monotonic_time(:millisecond)})
    {status, body} = reply.(query)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end
end
