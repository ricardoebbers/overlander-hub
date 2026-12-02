defmodule OverlanderWeb.SessionController do
  use OverlanderWeb, :controller

  alias OverlanderWeb.UserAuth

  @doc "Turns a sealed handoff from the passkey LiveViews into the session cookie."
  def create(conn, %{"t" => sealed}) do
    case UserAuth.open_handoff(sealed) do
      {:ok, session_token} ->
        UserAuth.log_in(conn, session_token)

      {:error, _} ->
        conn
        |> put_flash(:error, gettext("The sign-in link expired. Try again."))
        |> redirect(to: ~p"/sign-in")
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/sign-in")

  def delete(conn, _params), do: UserAuth.log_out(conn)
end
