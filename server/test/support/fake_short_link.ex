defmodule Overlander.FakeShortLink do
  @moduledoc """
  A local stand-in for Google Maps' short-link host (`maps.app.goo.gl`), so
  tests never reach Google. `start!/1` serves `reply` (a function of the
  request path returning `{status, headers, body}`), points
  `:maps_short_link_url` at it until the test ends, and sends
  `{:short_link_request, path, user_agent}` to the test process for every
  request. Tests that use it cannot be async.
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
    previous = Application.fetch_env!(:overlander, :maps_short_link_url)
    Application.put_env(:overlander, :maps_short_link_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:overlander, :maps_short_link_url, previous) end)
  end

  @doc "A redirect to `location`, as the short-link host answers."
  def redirect(location), do: {302, [{"location", location}], ""}

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, reply}) do
    [user_agent] = Plug.Conn.get_req_header(conn, "user-agent")
    send(test, {:short_link_request, conn.request_path, user_agent})
    {status, headers, body} = reply.(conn.request_path)

    headers
    |> Enum.reduce(conn, fn {name, value}, conn ->
      Plug.Conn.put_resp_header(conn, name, value)
    end)
    |> Plug.Conn.send_resp(status, body)
  end
end
