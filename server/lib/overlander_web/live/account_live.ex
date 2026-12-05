defmodule OverlanderWeb.AccountLive do
  @moduledoc """
  Own account: name, language and passkeys (US-01, AD-09), and
  notifications (#25): a Pushover key confirmed by a code and a Telegram chat
  linked by sending the bot a code (#89), one or both, in the order the
  person chooses (#88), whether to hear when a trip starts and ends (#144),
  and quiet hours. The owner also chooses which alerts to get and how long an
  unanswered critical alert waits before it goes to the next channel; readers
  never get alerts (#94), so they are not offered. Each channel is offered
  only when the server has its token; a confirmed one stays listed, and
  removable, without it.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Accounts
  alias Overlander.Accounts.{Scope, WebAuthn}
  alias Overlander.Notifications
  alias Overlander.Notifications.{Channel, Pushover, Telegram}
  alias OverlanderWeb.PasskeyMessages

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(page_title: gettext("My account"), challenge: nil, error: nil, label: nil)
     |> assign(telegram_link: nil)
     |> assign(name_form: to_form(%{"name" => user.name}, as: :account))
     |> assign(locale_form: to_form(%{"locale" => user.locale || ""}, as: :preferences))
     |> load_passkeys()
     |> load_notifications()}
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

  def handle_event("send_code", %{"channel" => params}, socket) do
    case Notifications.send_code(socket.assigns.current_scope, params) do
      {:ok, _channel} ->
        {:noreply,
         socket
         |> load_notifications()
         |> put_flash(:info, gettext("Code sent. It arrives in the Pushover app."))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, channel_form: to_form(changeset))}

      {:error, {:rejected, reason}} ->
        {:noreply,
         put_flash(socket, :error, gettext("Pushover refused it: %{reason}", reason: reason))}

      {:error, _unavailable} ->
        {:noreply, put_flash(socket, :error, gettext("Pushover is unreachable. Try again."))}
    end
  end

  def handle_event("confirm_code", %{"confirm" => %{"code" => code}}, socket) do
    case Notifications.confirm(socket.assigns.current_scope, code) do
      {:ok, _channel} ->
        {:noreply,
         socket |> load_notifications() |> put_flash(:info, gettext("Pushover confirmed."))}

      {:error, :wrong_code} ->
        {:noreply, put_flash(socket, :error, gettext("Wrong code."))}

      # Several "Send code" (tabs, #195, or tapped again, #206): any push may
      # arrive last.
      {:error, :replaced} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext("This code was replaced by a newer one. Type another code you received.")
         )}

      {:error, _expired_or_too_many} ->
        {:noreply,
         put_flash(socket, :error, gettext("This code no longer works. Send a new one."))}
    end
  end

  # The code is kept in the page only: the server stores its hash.
  def handle_event("start_telegram", _params, socket) do
    case Notifications.start_telegram(socket.assigns.current_scope) do
      {:ok, link} ->
        {:noreply, socket |> load_notifications() |> assign(telegram_link: link)}

      {:error, {:rejected, reason}} ->
        {:noreply,
         put_flash(socket, :error, gettext("Telegram refused it: %{reason}", reason: reason))}

      {:error, _unavailable} ->
        {:noreply, put_flash(socket, :error, gettext("Telegram is unreachable. Try again."))}
    end
  end

  # No code on the page (a stale tap after the link closed): nothing to check.
  def handle_event("check_telegram", _params, %{assigns: %{telegram_link: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("check_telegram", _params, socket) do
    %{current_scope: scope, telegram_link: %{code: code}} = socket.assigns

    case Notifications.check_telegram(scope, code) do
      {:ok, _channel} ->
        {:noreply,
         socket
         |> load_notifications()
         |> assign(telegram_link: nil)
         |> put_flash(:info, gettext("Telegram linked."))}

      {:error, :waiting} ->
        {:noreply, put_flash(socket, :error, gettext("The bot has not received the code yet."))}

      # "Link Telegram" in another tab or device since (#195).
      {:error, :replaced} ->
        {:noreply,
         socket
         |> assign(telegram_link: nil)
         |> put_flash(
           :error,
           gettext(
             "A newer code was made in another tab or device, so this one no longer works. Use the code shown there, or link Telegram again here."
           )
         )}

      {:error, :expired} ->
        {:noreply,
         socket
         |> assign(telegram_link: nil)
         |> put_flash(:error, gettext("This code no longer works. Link Telegram again."))}

      {:error, {:rejected, reason}} ->
        {:noreply,
         put_flash(socket, :error, gettext("Telegram refused it: %{reason}", reason: reason))}

      {:error, _unavailable} ->
        {:noreply, put_flash(socket, :error, gettext("Telegram is unreachable. Try again."))}
    end
  end

  def handle_event("remove_channel", %{"kind" => kind}, socket) do
    :ok = Notifications.delete_channel(socket.assigns.current_scope, kind)

    message =
      if kind == "telegram", do: gettext("Telegram removed."), else: gettext("Pushover removed.")

    {:noreply, socket |> load_notifications() |> put_flash(:info, message)}
  end

  def handle_event("put_first", %{"kind" => kind}, socket) do
    :ok = Notifications.put_channel_first(socket.assigns.current_scope, kind)
    {:noreply, load_notifications(socket)}
  end

  def handle_event("save_notifications", %{"settings" => params}, socket) do
    case Notifications.update_settings(socket.assigns.current_scope, params) do
      {:ok, _settings} ->
        {:noreply,
         socket
         |> load_notifications()
         |> put_flash(:info, gettext("Notification preferences saved."))}

      {:error, changeset} ->
        {:noreply, assign(socket, settings_form: to_form(changeset))}
    end
  end

  defp load_notifications(socket) do
    scope = socket.assigns.current_scope
    channels = Notifications.list_channels(scope)
    pushover = Enum.find(channels, &(&1.kind == "pushover"))
    telegram = Enum.find(channels, &(&1.kind == "telegram"))

    assign(socket,
      # Alerts are the owner's (#94).
      alerts?: Scope.owner?(scope),
      pushover?: Pushover.configured?(),
      telegram?: Telegram.configured?(),
      confirmed: Enum.filter(channels, & &1.confirmed_at),
      pushover: pushover,
      telegram: telegram,
      channel_form: to_form(Notifications.change_channel(pushover || %Channel{})),
      settings_form: to_form(Notifications.change_settings(Notifications.get_settings(scope)))
    )
  end

  defp load_passkeys(socket),
    do: assign(socket, passkeys: Accounts.list_passkeys(socket.assigns.current_scope.user))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div id="account" phx-hook="Passkey" class="space-y-8">
        <section class="space-y-4">
          <.header>{gettext("My account")}</.header>
          <.form
            for={@name_form}
            id="name-form"
            phx-submit="save_name"
            class="flex flex-wrap items-end gap-2"
          >
            <div class="flex-1 min-w-[min(12rem,100%)]">
              <.input field={@name_form[:name]} label={gettext("Name")} required />
            </div>
            <button class="btn">{gettext("Save")}</button>
          </.form>
          <.form
            for={@locale_form}
            id="locale-form"
            phx-submit="save_locale"
            class="flex flex-wrap items-end gap-2"
          >
            <div class="flex-1 min-w-[min(12rem,100%)]">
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

        <%!-- On a phone the bottom bar has no room for people (Layouts.app). --%>
        <.link :if={Scope.owner?(@current_scope)} navigate={~p"/people"} class="btn">
          <.icon name="hero-users" class="size-5" />
          {gettext("People and invites")}
        </.link>

        <section class="space-y-4">
          <h2 class="text-xl font-semibold">Passkeys</h2>
          <ul id="passkeys" class="divide-y">
            <li
              :for={pk <- @passkeys}
              id={"passkey-#{pk.id}"}
              class="flex flex-wrap items-center py-2 gap-2"
            >
              <span class="flex-1 break-words">{pk.label}</span>
              <span class="text-sm text-muted">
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
                class="btn btn-ghost btn-sm text-error"
              >
                <.icon name="hero-trash" class="size-4" />
                {gettext("Remove")}
              </button>
            </li>
          </ul>
          <.form
            for={%{}}
            as={:passkey}
            id="add-passkey-form"
            phx-submit="add_passkey"
            class="flex flex-wrap items-end gap-2"
          >
            <div class="flex-1 min-w-[min(12rem,100%)]">
              <.input
                name="passkey[label]"
                value=""
                label={gettext("Device name")}
                placeholder="MacBook…"
              />
            </div>
            <button class="btn">{gettext("Add a passkey on this device")}</button>
          </.form>
          <.error :if={@error} id="account-error" role="alert">{@error}</.error>
        </section>

        <section id="notifications" class="space-y-4">
          <h2 class="text-xl font-semibold">{gettext("Notifications")}</h2>
          <p :if={!@pushover?} id="pushover-off" class="text-sm text-muted">
            {gettext("Pushover is not set up on this server yet.")}
          </p>
          <%!-- The person's order: messages go to the first. --%>
          <ol :if={@confirmed != []} id="channels" class="space-y-2">
            <li
              :for={{channel, i} <- Enum.with_index(@confirmed, 1)}
              id={"#{channel.kind}-confirmed"}
              class="flex flex-wrap items-center gap-2"
            >
              <span class="font-semibold tabular-nums">{i}.</span>
              <.status level={:green}>{Channel.kind_name(channel.kind)}</.status>
              <span class="flex-1">
                {if channel.kind == "pushover",
                  do:
                    gettext("Confirmed, key ending in %{end}",
                      end: String.slice(channel.address, -4, 4)
                    ),
                  else: gettext("Linked")}
              </span>
              <button
                :if={i > 1}
                id={"first-#{channel.kind}"}
                phx-click="put_first"
                phx-value-kind={channel.kind}
                class="btn btn-ghost btn-sm"
              >
                <.icon name="hero-arrow-up" class="size-4" />
                {gettext("Make first")}
              </button>
              <button
                id={"remove-#{channel.kind}"}
                phx-click="remove_channel"
                phx-value-kind={channel.kind}
                data-confirm={
                  if channel.kind == "pushover",
                    do: gettext("Stop notifications on Pushover?"),
                    else: gettext("Stop notifications on Telegram?")
                }
                class="btn btn-ghost btn-sm text-error"
              >
                <.icon name="hero-trash" class="size-4" />
                {gettext("Remove")}
              </button>
            </li>
          </ol>
          <p :if={length(@confirmed) > 1} id="channel-order" class="text-sm text-muted">
            {if @alerts?,
              do:
                gettext(
                  "Messages go to the first channel. A critical alert also goes to the next one when the first does not deliver it, or when it is not answered on the alerts page in the time set below."
                ),
              else: gettext("Messages go to the first channel.")}
          </p>
          <div :if={@pushover? && !(@pushover && @pushover.confirmed_at)} class="space-y-2">
            <.form
              for={@channel_form}
              id="channel-form"
              phx-submit="send_code"
              class="flex flex-wrap items-end gap-2"
            >
              <div class="flex-1 min-w-[min(12rem,100%)]">
                <.input
                  field={@channel_form[:address]}
                  label={gettext("Pushover user key")}
                  autocomplete="off"
                  required
                />
              </div>
              <button class="btn">{gettext("Send code")}</button>
            </.form>
            <.form
              :if={@pushover && @pushover.code_hash}
              for={%{}}
              as={:confirm}
              id="confirm-form"
              phx-submit="confirm_code"
              class="flex flex-wrap items-end gap-2"
            >
              <div class="flex-1 min-w-[min(12rem,100%)]">
                <.input
                  name="confirm[code]"
                  value=""
                  label={gettext("Code received on Pushover")}
                  inputmode="numeric"
                  autocomplete="one-time-code"
                  required
                />
              </div>
              <button class="btn btn-primary">{gettext("Confirm")}</button>
            </.form>
          </div>

          <div
            :if={@telegram? && !(@telegram && @telegram.confirmed_at)}
            id="telegram"
            class="space-y-2"
          >
            <button :if={!@telegram_link} id="start-telegram" phx-click="start_telegram" class="btn">
              {gettext("Link Telegram")}
            </button>
            <div :if={@telegram_link} id="telegram-link" class="space-y-2">
              <p class="max-w-prose">
                {gettext(
                  "Open Telegram and press Start, or send @%{bot} this code. Then come back here. The code works for 15 minutes.",
                  bot: @telegram_link.bot
                )}
              </p>
              <code id="telegram-code" class="block break-all select-all">{@telegram_link.code}</code>
              <div class="flex flex-wrap gap-2">
                <a
                  id="open-telegram"
                  href={"https://t.me/#{@telegram_link.bot}?start=#{@telegram_link.code}"}
                  target="_blank"
                  rel="noopener noreferrer"
                  class="btn"
                >
                  {gettext("Open Telegram")}
                </a>
                <button id="check-telegram" phx-click="check_telegram" class="btn btn-primary">
                  {gettext("I sent it")}
                </button>
              </div>
            </div>
          </div>

          <.form
            for={@settings_form}
            id="notification-settings-form"
            phx-submit="save_notifications"
            class="space-y-2"
          >
            <.input
              :if={@alerts?}
              field={@settings_form[:alert_critical]}
              type="checkbox"
              label={gettext("Critical alerts")}
            />
            <.input
              :if={@alerts?}
              field={@settings_form[:alert_warning]}
              type="checkbox"
              label={gettext("Warnings")}
            />
            <.input
              field={@settings_form[:trip_start_end]}
              type="checkbox"
              label={gettext("When a trip starts and ends")}
            />
            <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
              <.input
                field={@settings_form[:quiet_from]}
                type="time"
                label={gettext("Quiet hours from")}
              />
              <.input field={@settings_form[:quiet_until]} type="time" label={gettext("until")} />
              <.input field={@settings_form[:time_zone]} label={gettext("Time zone")} required />
            </div>
            <.input
              :if={@alerts?}
              field={@settings_form[:escalate_after_min]}
              type="number"
              min="0"
              max="1440"
              label={gettext("Minutes to the next channel")}
              required
            />
            <p :if={@alerts?} class="text-sm text-muted">
              {gettext(
                "A critical alert nobody answers on the alerts page goes to your next channel after these minutes; 0: never."
              )}
            </p>
            <p class="text-sm text-muted">
              {if @alerts?,
                do:
                  gettext(
                    "Critical alerts arrive during quiet hours too; everything else waits until they end."
                  ),
                else: gettext("Messages wait until quiet hours end.")}
            </p>
            <button class="btn">{gettext("Save")}</button>
          </.form>
        </section>

        <.link href={~p"/session"} method="delete" class="btn btn-ghost">{gettext("Sign out")}</.link>
      </div>
    </Layouts.app>
    """
  end
end
