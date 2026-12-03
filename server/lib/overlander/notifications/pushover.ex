defmodule Overlander.Notifications.Pushover do
  @moduledoc """
  Sends one message through Pushover's Message API
  (https://pushover.net/api) with OTP's `:httpc`. The app token
  (`PUSHOVER_APP_TOKEN`) is the owner's Pushover application; each person
  gives their own user key. Nothing is sent while the token is missing.

  Pushover asks clients not to repeat a request it refused with a 4xx: those
  come back as `{:error, {:rejected, reason}}`, anything else (network, 5xx,
  429) as `{:error, :unavailable}`, which may be retried.
  """

  @http_timeout_ms 10_000

  @doc "Whether the server has a Pushover app token."
  @spec configured?() :: boolean()
  def configured?, do: config()[:app_token] not in [nil, ""]

  @doc """
  Sends `message` with `title` to `user_key`. Options: `:priority` (-2..1,
  default 0) and `:timestamp` (a `DateTime` shown as the message's time).
  """
  @spec push(String.t(), String.t(), String.t(), keyword()) ::
          :ok | {:error, :not_configured | :unavailable | {:rejected, String.t()}}
  def push(user_key, title, message, opts \\ []) do
    if configured?() do
      fields =
        [
          token: config()[:app_token],
          user: user_key,
          title: title,
          message: message,
          priority: Keyword.get(opts, :priority, 0)
        ] ++ timestamp(opts[:timestamp])

      request(URI.encode_query(fields))
    else
      {:error, :not_configured}
    end
  end

  defp timestamp(nil), do: []
  defp timestamp(%DateTime{} = at), do: [timestamp: DateTime.to_unix(at)]

  defp request(body) do
    http_options = [
      timeout: @http_timeout_ms,
      connect_timeout: @http_timeout_ms,
      ssl: :httpc.ssl_verify_host_options(true)
    ]

    request =
      {String.to_charlist(config()[:url]), [], ~c"application/x-www-form-urlencoded", body}

    case :httpc.request(:post, request, http_options, body_format: :binary) do
      {:ok, {{_version, 200, _reason}, _headers, _body}} ->
        :ok

      {:ok, {{_version, 429, _reason}, _headers, _body}} ->
        {:error, :unavailable}

      {:ok, {{_version, status, _reason}, _headers, body}} when status in 400..499 ->
        rejected(body)

      _other ->
        {:error, :unavailable}
    end
  end

  # Pushover explains a refusal in `errors`; kept short for the delivery log.
  defp rejected(body) do
    reason =
      case Jason.decode(body) do
        {:ok, %{"errors" => errors}} when is_list(errors) and errors != [] ->
          errors |> Enum.filter(&is_binary/1) |> Enum.join("; ") |> String.slice(0, 200)

        _ ->
          "refused"
      end

    {:error, {:rejected, reason}}
  end

  defp config, do: Application.fetch_env!(:overlander, :pushover)
end
