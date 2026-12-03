defmodule Overlander.FakePushover do
  @moduledoc """
  A local stand-in for Pushover's `/1/messages.json`, so tests never reach the
  real service. `start!/1` serves `reply` (a function of the request's form
  fields returning `{status, body}`, by default Pushover's success reply),
  points `:pushover` at it until the test ends, and sends
  `{:pushover, fields}` to the test process for every request. Tests that use
  it cannot be async.
  """
  @behaviour Plug

  import ExUnit.Callbacks

  @ok {200, ~s({"status":1,"request":"00000000-0000-0000-0000-000000000000"})}

  def start!(reply \\ fn _fields -> @ok end) do
    server =
      start_supervised!(
        Supervisor.child_spec(
          {Bandit,
           plug: {__MODULE__, {self(), reply}}, ip: :loopback, port: 0, startup_log: false},
          id: make_ref()
        )
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    previous = Application.fetch_env!(:overlander, :pushover)

    Application.put_env(
      :overlander,
      :pushover,
      Keyword.put(previous, :url, "http://127.0.0.1:#{port}/1/messages.json")
    )

    on_exit(fn -> Application.put_env(:overlander, :pushover, previous) end)
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, reply}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    fields = URI.decode_query(body)
    send(test, {:pushover, fields})
    {status, body} = reply.(fields)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end
end
