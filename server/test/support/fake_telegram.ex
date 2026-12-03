defmodule Overlander.FakeTelegram do
  @moduledoc """
  A local stand-in for Telegram's Bot API (`/bot<token>/<method>`), so tests
  never reach the real service. `start!/1` points `:telegram` at it until the
  test ends and sends `{:telegram, method, fields}` to the test process for
  every request. `getMe` answers with a made-up bot, `sendMessage` succeeds,
  and `getUpdates` returns what `message/3` queued, from the requested offset
  on, as Telegram does (lower ids count as confirmed). `reply`, a function of
  the method and the form fields, overrides any answer by returning
  `{status, body}`, or `nil` to keep the default. Tests that use it cannot be
  async.
  """
  @behaviour Plug

  import ExUnit.Callbacks

  @bot "TesteOverlanderBot"

  def bot, do: @bot

  def start!(reply \\ fn _method, _fields -> nil end) do
    updates = start_supervised!({Agent, fn -> [] end}, id: make_ref())

    server =
      start_supervised!(
        Supervisor.child_spec(
          {Bandit,
           plug: {__MODULE__, {self(), reply, updates}},
           ip: :loopback,
           port: 0,
           startup_log: false},
          id: make_ref()
        )
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    previous = Application.fetch_env!(:overlander, :telegram)

    Application.put_env(
      :overlander,
      :telegram,
      Keyword.put(previous, :url, "http://127.0.0.1:#{port}")
    )

    on_exit(fn -> Application.put_env(:overlander, :telegram, previous) end)
    updates
  end

  @doc "Queues an update for `getUpdates`: `text` sent in a chat of `type`."
  def message(updates, chat_id, text, type \\ "private") do
    Agent.update(updates, fn queued ->
      id = length(queued) + 1

      update = %{
        "update_id" => id,
        "message" => %{"chat" => %{"id" => chat_id, "type" => type}, "text" => text}
      }

      queued ++ [update]
    end)
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, reply, updates}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    fields = URI.decode_query(body)
    method = conn.path_info |> List.last()
    send(test, {:telegram, method, fields})
    {status, body} = reply.(method, fields) || default(method, fields, updates)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end

  defp default("getMe", _fields, _updates),
    do: ok(%{"id" => 1, "is_bot" => true, "username" => @bot})

  defp default("getUpdates", fields, updates) do
    offset = String.to_integer(fields["offset"] || "0")
    ok(Agent.get(updates, fn queued -> Enum.filter(queued, &(&1["update_id"] >= offset)) end))
  end

  defp default("sendMessage", fields, _updates),
    do: ok(%{"message_id" => 1, "text" => fields["text"]})

  defp ok(result), do: {200, Jason.encode!(%{"ok" => true, "result" => result})}
end
