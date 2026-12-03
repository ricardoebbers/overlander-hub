defmodule OverlanderWeb.UserAuth do
  @moduledoc """
  Session cookie handling and route guards. A browser holds a random session
  token; `current_scope` is built from it on every request and LiveView mount.
  """
  use OverlanderWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Overlander.Accounts
  alias Overlander.Accounts.Scope

  @session_key "user_token"
  @handoff_salt "passkey login handoff"
  @handoff_max_age 60
  # The session cookie holds at most 4 kB; a longer path is not remembered.
  @max_return_to_bytes 2_500

  # ── Handoff from LiveView to the session cookie ────────────────────────

  @doc """
  LiveViews cannot write cookies. After a passkey check succeeds, the LiveView
  makes a session and redirects to `SessionController` with this sealed,
  short-lived wrapper around the session token.
  """
  @spec seal_handoff(String.t()) :: String.t()
  def seal_handoff(session_token),
    do: Phoenix.Token.encrypt(OverlanderWeb.Endpoint, @handoff_salt, session_token)

  @doc "Opens a handoff made by `seal_handoff/1` in the last minute."
  @spec open_handoff(String.t()) :: {:ok, String.t()} | {:error, atom()}
  def open_handoff(sealed),
    do:
      Phoenix.Token.decrypt(OverlanderWeb.Endpoint, @handoff_salt, sealed,
        max_age: @handoff_max_age
      )

  @doc """
  Puts a session token in a fresh cookie session and sends the user back to
  where `store_return_to/2` saw them go while signed out, else home.
  """
  def log_in(conn, session_token) do
    user = Accounts.get_user_by_session(session_token)
    return_to = get_session(conn, :user_return_to)

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(@session_key, session_token)
    |> put_session(:live_socket_id, user && Accounts.live_socket_id(user))
    |> redirect(to: return_to || ~p"/")
  end

  @doc "Ends the session in the database and the cookie, and closes its live sockets."
  def log_out(conn) do
    token = get_session(conn, @session_key)
    token && Accounts.delete_session(token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      OverlanderWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> redirect(to: ~p"/sign-in")
  end

  # ── Plugs ──────────────────────────────────────────────────────────────

  @doc "Assigns `current_scope` (nil when signed out)."
  def fetch_current_scope(conn, _opts) do
    user = conn |> get_session(@session_key) |> then(&(&1 && Accounts.get_user_by_session(&1)))
    assign(conn, :current_scope, Scope.for_user(user))
  end

  @doc """
  Remembers the page a signed-out visitor asked for, for `log_in/2` to send
  them back to after the passkey (a link shared from the phone, #105). Only
  this app's own path is kept (`current_path/1`, never a host), and only
  when it fits in the session cookie.
  """
  def store_return_to(%{method: "GET", assigns: %{current_scope: nil}} = conn, _opts) do
    path = current_path(conn)

    if byte_size(path) <= @max_return_to_bytes,
      do: put_session(conn, :user_return_to, path),
      else: conn
  end

  def store_return_to(conn, _opts), do: conn

  @doc "Sends signed-out visitors to the sign-in page."
  def require_authenticated(conn, _opts) do
    if conn.assigns.current_scope,
      do: conn,
      else: conn |> redirect(to: ~p"/sign-in") |> halt()
  end

  @doc "Only the owner gets through."
  def require_owner(conn, _opts) do
    if Scope.owner?(conn.assigns.current_scope),
      do: conn,
      else: conn |> put_status(:forbidden) |> text("Forbidden") |> halt()
  end

  # ── LiveView hooks ─────────────────────────────────────────────────────

  @doc """
  `live_session` hooks: `:mount_current_scope`, `:require_authenticated`,
  `:require_owner`, `:redirect_if_authenticated`.
  """
  def on_mount(:mount_current_scope, _params, session, socket),
    do: {:cont, mount_current_scope(socket, session)}

  def on_mount(:require_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope,
      do: {:cont, socket},
      else: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/sign-in")}
  end

  def on_mount(:require_owner, params, session, socket) do
    case on_mount(:require_authenticated, params, session, socket) do
      {:cont, socket} ->
        if Scope.owner?(socket.assigns.current_scope),
          do: {:cont, socket},
          else: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}

      halted ->
        halted
    end
  end

  def on_mount(:redirect_if_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope,
      do: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")},
      else: {:cont, socket}
  end

  defp mount_current_scope(socket, session) do
    Phoenix.Component.assign_new(socket, :current_scope, fn ->
      session
      |> Map.get(@session_key)
      |> then(&(&1 && Accounts.get_user_by_session(&1)))
      |> Scope.for_user()
    end)
  end
end
