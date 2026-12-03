defmodule Overlander.FakeShortLink do
  @moduledoc """
  A local stand-in for Google Maps' short-link host (`maps.app.goo.gl`), so
  tests never reach Google. `start!/1` serves `reply` (a function of the
  request path returning `{status, headers, body}`), points
  `:maps_short_link_url` at it for the calling test and the processes it
  starts (`Overlander.Config`), and sends `{:short_link_request, path,
  user_agent}` to the test process for every request.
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
    Overlander.Config.put(:maps_short_link_url, "http://127.0.0.1:#{port}")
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
