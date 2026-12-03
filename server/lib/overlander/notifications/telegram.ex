defmodule Overlander.Notifications.Telegram do
  @moduledoc """
  Talks to the owner's Telegram bot through the Bot API
  (https://core.telegram.org/bots/api) with OTP's `:httpc`, as
  `Overlander.Notifications.Pushover` does. The bot token
  (`TELEGRAM_BOT_TOKEN`) is the owner's, from BotFather; nothing is sent or
  read while it is missing. The token goes in the request path, so it never
  leaves this module: errors carry Telegram's own description only.

  Everything Telegram answers is checked before use: a reply that is not the
  documented shape counts as `:unavailable`, and in `updates/1` an update that
  is not a text message from a private chat is skipped.

  A request Telegram refuses (4xx other than 429) comes back as
  `{:error, {:rejected, reason}}` and is not repeated; anything else
  (network, 5xx, 429) as `{:error, :unavailable}`, which may be retried.
  """

  @http_timeout_ms 10_000

  @type error :: :not_configured | :unavailable | {:rejected, String.t()}

  @doc "Whether the server has a Telegram bot token."
  @spec configured?() :: boolean()
  def configured?, do: config()[:bot_token] not in [nil, ""]

  @doc "Sends plain `text` (no Markdown or HTML) to the private chat `chat_id`."
  @spec send_message(String.t(), String.t()) :: :ok | {:error, error()}
  def send_message(chat_id, text) do
    with {:ok, _message} <- call("sendMessage", chat_id: chat_id, text: text), do: :ok
  end

  @doc "The bot's username, for the `t.me` link people open to send their code."
  @spec bot_username() :: {:ok, String.t()} | {:error, error()}
  def bot_username do
    case call("getMe", []) do
      # Telegram usernames: 5 to 32 letters, digits and underscores.
      {:ok, %{"username" => name}} when is_binary(name) ->
        if name =~ ~r/\A[A-Za-z0-9_]{5,32}\z/, do: {:ok, name}, else: {:error, :unavailable}

      {:ok, _other} ->
        {:error, :unavailable}

      error ->
        error
    end
  end

  @doc """
  Text messages sent to the bot in private chats since `offset`, as
  `{chat_id, text}`, and the offset that confirms them (Telegram then drops
  them). Other updates (groups, edits, stickers) are skipped but confirmed too.
  """
  @spec updates(integer()) :: {:ok, [{String.t(), String.t()}], integer()} | {:error, error()}
  def updates(offset) do
    case call("getUpdates", offset: offset, timeout: 0, allowed_updates: ~s(["message"])) do
      {:ok, updates} when is_list(updates) ->
        ids = for %{"update_id" => id} when is_integer(id) <- updates, do: id
        next = if ids == [], do: offset, else: Enum.max(ids) + 1
        {:ok, Enum.flat_map(updates, &private_text/1), next}

      {:ok, _other} ->
        {:error, :unavailable}

      error ->
        error
    end
  end

  defp private_text(%{
         "message" => %{"chat" => %{"id" => id, "type" => "private"}, "text" => text}
       })
       when is_integer(id) and is_binary(text),
       do: [{Integer.to_string(id), text}]

  defp private_text(_update), do: []

  defp call(method, fields) do
    if configured?() do
      request(method, URI.encode_query(fields))
    else
      {:error, :not_configured}
    end
  end

  defp request(method, body) do
    http_options = [
      timeout: @http_timeout_ms,
      connect_timeout: @http_timeout_ms,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    url = "#{config()[:url]}/bot#{config()[:bot_token]}/#{method}"
    request = {String.to_charlist(url), [], ~c"application/x-www-form-urlencoded", body}

    case :httpc.request(:post, request, http_options, body_format: :binary) do
      {:ok, {{_version, 200, _reason}, _headers, body}} ->
        case Jason.decode(body) do
          {:ok, %{"ok" => true, "result" => result}} -> {:ok, result}
          _ -> {:error, :unavailable}
        end

      {:ok, {{_version, 429, _reason}, _headers, _body}} ->
        {:error, :unavailable}

      {:ok, {{_version, status, _reason}, _headers, body}} when status in 400..499 ->
        rejected(body)

      _other ->
        {:error, :unavailable}
    end
  end

  # Telegram explains a refusal in `description`; kept short for the delivery log.
  defp rejected(body) do
    reason =
      case Jason.decode(body) do
        {:ok, %{"description" => text}} when is_binary(text) and text != "" ->
          String.slice(text, 0, 200)

        _ ->
          "refused"
      end

    {:error, {:rejected, reason}}
  end

  defp config, do: Application.fetch_env!(:overlander, :telegram)
end
