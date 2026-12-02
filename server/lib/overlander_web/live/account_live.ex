defmodule OverlanderWeb.AccountLive do
  @moduledoc "Own account: name and passkeys (US-01, AD-09)."
  use OverlanderWeb, :live_view

  alias Overlander.Accounts
  alias Overlander.Accounts.WebAuthn
  alias OverlanderWeb.PasskeyMessages

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(page_title: gettext("My account"), challenge: nil, error: nil, label: nil)
     |> assign(name_form: to_form(%{"name" => user.name}, as: :account))
     |> assign(locale_form: to_form(%{"locale" => user.locale || ""}, as: :preferences))
     |> load_passkeys()}
  end

  @impl true
  # A full redirect, so the session and the next render pick up the new language.
  def handle_event("save_locale", %{"preferences" => params}, socket) do
    scope = socket.assigns.current_scope

    case Accounts.update_locale(scope, scope.user, params) do
      {:ok, _} -> {:noreply, redirect(socket, to: ~p"/account")}
      {:error, _} -> {:noreply, put_flash(socket, :error, gettext("Unknown language."))}
    end
  end

  def handle_event("save_name", %{"account" => params}, socket) do
    scope = socket.assigns.current_scope

    case Accounts.update_name(scope, scope.user, params) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(current_scope: %{scope | user: user})
         |> put_flash(:info, gettext("Name updated."))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Invalid name."))}
    end
  end

  def handle_event("add_passkey", %{"passkey" => %{"label" => label}}, socket) do
    user = socket.assigns.current_scope.user
    {challenge, options} = WebAuthn.registration_options(user.webauthn_handle, user.name)
    label = if String.trim(label) == "", do: "Passkey", else: String.trim(label)

    {:noreply,
     socket
     |> assign(challenge: challenge, label: label, error: nil)
     |> push_event("passkey:create", %{options: options})}
  end

  def handle_event("passkey:created", _response, %{assigns: %{challenge: nil}} = socket),
    do: {:noreply, assign(socket, error: PasskeyMessages.for_reason(:no_challenge))}

  def handle_event("passkey:created", response, socket) do
    %{current_scope: scope, challenge: challenge, label: label} = socket.assigns

    case Accounts.add_passkey(scope, challenge, response, label) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(challenge: nil)
         |> load_passkeys()
         |> put_flash(:info, gettext("Passkey added."))}

      {:error, reason} ->
        {:noreply, assign(socket, challenge: nil, error: PasskeyMessages.for_reason(reason))}
    end
  end

  def handle_event("passkey:failed", %{"name" => name}, socket),
    do: {:noreply, assign(socket, challenge: nil, error: PasskeyMessages.for_browser(name))}

  def handle_event("remove_passkey", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with %{} = passkey <- Accounts.get_passkey(scope, id),
         {:ok, _} <- Accounts.delete_passkey(scope, passkey) do
      {:noreply, socket |> load_passkeys() |> put_flash(:info, gettext("Passkey removed."))}
    else
      {:error, :last_passkey} ->
        {:noreply,
         put_flash(socket, :error, gettext("This is your only passkey. Add another one first."))}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Could not remove it."))}
    end
  end

  defp load_passkeys(socket),
    do: assign(socket, passkeys: Accounts.list_passkeys(socket.assigns.current_scope.user))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div id="account" phx-hook="Passkey" class="space-y-8">
        <section>
          <h1 class="text-2xl font-semibold mb-3">{gettext("My account")}</h1>
          <.form for={@name_form} id="name-form" phx-submit="save_name" class="flex items-end gap-2">
            <div class="flex-1">
              <.input field={@name_form[:name]} label={gettext("Name")} required />
            </div>
            <button class="btn">{gettext("Save")}</button>
          </.form>
          <.form
            for={@locale_form}
            id="locale-form"
            phx-submit="save_locale"
            class="flex items-end gap-2 mt-3"
          >
            <div class="flex-1">
              <.input
                field={@locale_form[:locale]}
                type="select"
                label={gettext("Language")}
                options={[{gettext("Same as the browser"), ""} | OverlanderWeb.Locale.choices()]}
              />
            </div>
            <button class="btn">{gettext("Save")}</button>
          </.form>
        </section>

        <section>
          <h2 class="text-lg font-semibold mb-2">Passkeys</h2>
          <ul id="passkeys" class="divide-y">
            <li :for={pk <- @passkeys} id={"passkey-#{pk.id}"} class="flex items-center py-2 gap-2">
              <span class="flex-1">{pk.label}</span>
              <span class="text-xs text-zinc-500">
                {if pk.last_used_at,
                  do:
                    gettext("used on %{date}",
                      date: Calendar.strftime(pk.last_used_at, gettext("%d/%m/%Y"))
                    ),
                  else: gettext("never used")}
              </span>
              <button
                phx-click="remove_passkey"
                phx-value-id={pk.id}
                data-confirm={gettext("Remove this passkey?")}
                class="btn btn-ghost btn-sm"
              >
                {gettext("Remove")}
              </button>
            </li>
          </ul>
          <.form
            for={%{}}
            as={:passkey}
            id="add-passkey-form"
            phx-submit="add_passkey"
            class="flex items-end gap-2 mt-3"
          >
            <div class="flex-1">
              <.input
                name="passkey[label]"
                value=""
                label={gettext("Device name")}
                placeholder="MacBook…"
              />
            </div>
            <button class="btn">{gettext("Add a passkey on this device")}</button>
          </.form>
          <p :if={@error} id="account-error" class="text-sm text-red-600 mt-2">{@error}</p>
        </section>

        <.link href={~p"/session"} method="delete" class="btn btn-ghost">{gettext("Sign out")}</.link>
      </div>
    </Layouts.app>
    """
  end
end
