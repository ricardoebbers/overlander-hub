defmodule OverlanderWeb.InviteLive do
  @moduledoc """
  Opening an invite link: type your name (new person) and create a passkey.
  A device invite skips the name and adds a passkey to the existing person.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Accounts
  alias Overlander.Accounts.WebAuthn
  alias OverlanderWeb.PasskeyMessages
  alias OverlanderWeb.UserAuth

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    socket =
      assign(socket, page_title: gettext("Invite"), token: token, challenge: nil, identity: nil)

    case Accounts.fetch_invite(token) do
      {:ok, invite} ->
        form = to_form(%{"name" => invite.name_hint || "", "label" => ""}, as: :person)
        {:ok, assign(socket, invite: invite, form: form, error: nil)}

      {:error, reason} ->
        {:ok, assign(socket, invite: nil, form: nil, error: PasskeyMessages.for_reason(reason))}
    end
  end

  @impl true
  def handle_event("start", %{"person" => params}, socket) do
    name = String.trim(params["name"] || "")
    label = String.trim(params["label"] || "")
    invite = socket.assigns.invite

    if is_nil(invite.user) and name == "" do
      {:noreply, assign(socket, error: gettext("Type your name."))}
    else
      identity = Accounts.invite_identity(invite, name)
      {challenge, options} = WebAuthn.registration_options(identity.handle, identity.name)

      {:noreply,
       socket
       |> assign(
         challenge: challenge,
         identity: identity,
         label: if(label == "", do: "Passkey", else: label),
         error: nil
       )
       |> push_event("passkey:create", %{options: options})}
    end
  end

  def handle_event("passkey:created", _response, %{assigns: %{challenge: nil}} = socket),
    do: {:noreply, assign(socket, error: PasskeyMessages.for_reason(:no_challenge))}

  def handle_event("passkey:created", response, socket) do
    %{token: token, identity: identity, challenge: challenge, label: label} = socket.assigns

    case Accounts.register_with_invite(token, identity, challenge, response, label) do
      {:ok, _user, session_token} ->
        {:noreply,
         redirect(socket, to: ~p"/session/new?#{[t: UserAuth.seal_handoff(session_token)]}")}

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
      <div id="invite" phx-hook="Passkey" class="mx-auto max-w-sm space-y-4">
        <%= if @invite do %>
          <.header>
            {if @invite.user,
              do: gettext("New device for %{name}", name: @invite.user.name),
              else: gettext("Welcome to the trip")}
            <:subtitle>
              {gettext(
                "Create a passkey on this device. From now on it opens the dashboard, no password needed."
              )}
            </:subtitle>
          </.header>
          <.form for={@form} id="invite-form" phx-submit="start" class="space-y-3">
            <.input
              :if={is_nil(@invite.user)}
              field={@form[:name]}
              label={gettext("Your name")}
              autocomplete="name"
              required
            />
            <.input
              field={@form[:label]}
              label={gettext("Name of this device (optional)")}
              placeholder="iPhone, MacBook…"
              autocomplete="off"
            />
            <button id="invite-button" class="btn btn-primary w-full">{gettext("Create passkey")}</button>
          </.form>
        <% else %>
          <.header>{gettext("Invite")}</.header>
        <% end %>
        <.error :if={@error} id="invite-error" role="alert">{@error}</.error>
      </div>
    </Layouts.app>
    """
  end
end
