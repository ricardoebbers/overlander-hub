defmodule OverlanderWeb.Locale do
  @moduledoc """
  Picks the UI language (#41): the signed-in person's saved choice, else the
  browser's `Accept-Language`, else the default (`pt_BR`).

  As a plug (after `fetch_current_scope`) it sets the locale for the request
  and stores it in the session; as an `on_mount` hook it does the same for the
  LiveView process, which has its own Gettext locale.
  """
  import Plug.Conn

  alias Overlander.Accounts.Scope

  @backend OverlanderWeb.Gettext
  @session_key "locale"

  @doc "Locales the UI ships, default first."
  def locales, do: Overlander.Locales.all()

  @doc "Name of each locale in its own language, for the picker."
  def choices, do: [{"Português (Brasil)", "pt_BR"}, {"Español", "es"}, {"English", "en"}]

  @doc "BCP 47 tag for the `lang` attribute (pt_BR → pt-BR)."
  def html_lang(locale \\ Gettext.get_locale(@backend)), do: String.replace(locale, "_", "-")

  @doc """
  The locale to use: a saved one wins, then the first supported language in
  `Accept-Language` (by q-value), then the default.
  """
  @spec resolve(String.t() | nil, String.t() | nil) :: String.t()
  def resolve(saved, accept_language) do
    cond do
      saved in locales() -> saved
      match = from_accept_language(accept_language) -> match
      true -> default()
    end
  end

  @doc "Default locale."
  def default, do: Overlander.Locales.default()

  # ── Plug ───────────────────────────────────────────────────────────────

  def init(opts), do: opts

  def call(conn, _opts) do
    locale = resolve(saved(conn.assigns[:current_scope]), header(conn))
    Gettext.put_locale(@backend, locale)

    # Only touch the session when the locale changed, so the cookie is not rewritten on every request.
    if get_session(conn, @session_key) == locale,
      do: conn,
      else: put_session(conn, @session_key, locale)
  end

  # ── LiveView ───────────────────────────────────────────────────────────

  def on_mount(:default, _params, session, socket) do
    locale =
      case saved(socket.assigns[:current_scope]) do
        nil -> session[@session_key] || default()
        saved -> resolve(saved, nil)
      end

    Gettext.put_locale(@backend, locale)
    {:cont, socket}
  end

  # ── Helpers ────────────────────────────────────────────────────────────

  defp saved(%Scope{user: %{locale: locale}}), do: locale
  defp saved(_), do: nil

  defp header(conn), do: conn |> get_req_header("accept-language") |> List.first()

  defp from_accept_language(nil), do: nil

  defp from_accept_language(header) do
    header
    |> String.split(",", trim: true)
    |> Enum.map(&parse_range/1)
    # q=0 means "not acceptable" (RFC 9110).
    |> Enum.reject(fn range -> is_nil(range) or elem(range, 1) <= 0 end)
    |> Enum.sort_by(fn {_tag, q} -> q end, :desc)
    |> Enum.find_value(fn {tag, _q} -> match_locale(tag) end)
  end

  defp parse_range(range) do
    case String.split(String.trim(range), ";") do
      [tag | params] -> {String.downcase(tag), quality(params)}
      _ -> nil
    end
  end

  defp quality(params) do
    Enum.find_value(params, 1.0, fn param ->
      with "q=" <> value <- String.trim(param),
           {q, _} <- Float.parse(value) do
        q
      else
        _ -> nil
      end
    end)
  end

  # Any Portuguese variant gets Brazilian Portuguese; es-* and en-* map to es and en.
  defp match_locale("pt" <> _), do: "pt_BR"
  defp match_locale("es" <> _), do: "es"
  defp match_locale("en" <> _), do: "en"
  defp match_locale(_), do: nil
end
