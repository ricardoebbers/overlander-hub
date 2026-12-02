defmodule OverlanderWeb.LoginLive do
  @moduledoc "Sign-in with a passkey. No username: the passkey says who you are."
  use OverlanderWeb, :live_view

  alias Overlander.Accounts
  alias Overlander.Accounts.WebAuthn
  alias OverlanderWeb.PasskeyMessages
  alias OverlanderWeb.UserAuth

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: gettext("Sign in"), challenge: nil, error: nil)}
  end

  @impl true
  def handle_event("start", _params, socket) do
    {challenge, options} = WebAuthn.authentication_options()

    {:noreply,
     socket
     |> assign(challenge: challenge, error: nil)
     |> push_event("passkey:get", %{options: options})}
  end

  def handle_event("passkey:asserted", _response, %{assigns: %{challenge: nil}} = socket),
    do: {:noreply, assign(socket, error: PasskeyMessages.for_reason(:no_challenge))}

  def handle_event("passkey:asserted", response, socket) do
    case Accounts.sign_in_with_passkey(socket.assigns.challenge, response) do
      {:ok, _user, session_token} ->
        {:noreply,
         redirect(socket, to: ~p"/sessao/nova?#{[t: UserAuth.seal_handoff(session_token)]}")}

      {:error, reason} ->
        {:noreply, assign(socket, challenge: nil, error: PasskeyMessages.for_reason(reason))}
    end
  end

  def handle_event("passkey:failed", %{"name" => name}, socket),
    do: {:noreply, assign(socket, challenge: nil, error: PasskeyMessages.for_browser(name))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div id="login" phx-hook="Passkey" class="mx-auto max-w-sm space-y-4 text-center">
        <h1 class="text-2xl font-semibold">{gettext("Sign in")}</h1>
        <p class="text-sm text-zinc-500">
          {gettext("Use the passkey you created from your invite.")}
        </p>
        <button id="login-button" phx-click="start" class="btn btn-primary w-full">
          {gettext("Sign in with a passkey")}
        </button>
        <p :if={@error} id="login-error" class="text-sm text-red-600">{@error}</p>
      </div>
    </Layouts.app>
    """
  end
end
