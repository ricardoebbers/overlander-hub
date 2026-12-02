defmodule OverlanderWeb.PeopleLive do
  @moduledoc """
  Owner's page for people and invites (US-01..US-03, NT-05): invite with a
  template, see open links, edit access profiles, suspend, remove, and make a
  link that adds a passkey on a new device.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Accounts
  alias Overlander.Accounts.User

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("People"), new_link: nil, editing: nil, profile_form: nil)
     |> assign(invite_form: to_form(%{"template" => "amigo", "name_hint" => ""}, as: :invite))
     |> load()}
  end

  @impl true
  def handle_event("invite", %{"invite" => params}, socket) do
    case Accounts.create_reader_invite(socket.assigns.current_scope, params) do
      {:ok, raw, _invite} ->
        {:noreply, socket |> assign(new_link: invite_url(raw)) |> load()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Could not create the invite."))}
    end
  end

  def handle_event("device_link", %{"id" => id}, socket) do
    user = Accounts.get_user!(socket.assigns.current_scope, id)
    {:ok, raw, _} = Accounts.create_device_invite(socket.assigns.current_scope, user)
    {:noreply, socket |> assign(new_link: invite_url(raw)) |> load()}
  end

  def handle_event("revoke_invite", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    case Enum.find(socket.assigns.invites, &(to_string(&1.id) == id)) do
      nil -> :ok
      invite -> {:ok, _} = Accounts.revoke_invite(scope, invite)
    end

    {:noreply, load(socket)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    user = Accounts.get_user!(socket.assigns.current_scope, id)
    form = user |> User.profile_changeset(%{}) |> to_form(as: :profile)
    {:noreply, assign(socket, editing: user, profile_form: form)}
  end

  def handle_event("cancel_edit", _, socket),
    do: {:noreply, assign(socket, editing: nil, profile_form: nil)}

  def handle_event("save_profile", %{"profile" => params}, socket) do
    case Accounts.update_profile(socket.assigns.current_scope, socket.assigns.editing, params) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(editing: nil, profile_form: nil)
         |> put_flash(:info, gettext("Profile updated."))
         |> load()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, profile_form: to_form(cs, as: :profile))}
    end
  end

  def handle_event(action, %{"id" => id}, socket)
      when action in ["suspend", "reactivate", "remove"] do
    scope = socket.assigns.current_scope
    user = Accounts.get_user!(scope, id)

    result =
      case action do
        "suspend" -> Accounts.suspend_user(scope, user)
        "reactivate" -> Accounts.reactivate_user(scope, user)
        "remove" -> Accounts.delete_user(scope, user)
      end

    case result do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, _} -> {:noreply, put_flash(socket, :error, gettext("Action not allowed."))}
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    assign(socket, users: Accounts.list_users(scope), invites: Accounts.list_open_invites(scope))
  end

  defp invite_url(raw), do: url(~p"/convite/#{raw}")

  defp profile_summary(%User{role: "owner"}), do: gettext("Owner")

  defp profile_summary(user) do
    [
      if(user.location_precision == "exact",
        do: gettext("exact position"),
        else: gettext("city only")
      ),
      label_for(delay_options(), user.location_delay) |> String.downcase(),
      user.can_live_video && gettext("video"),
      user.can_album && gettext("album"),
      user.can_chat && gettext("chat")
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp template_options,
    do: [
      {gettext("Spouse"), "esposa"},
      {gettext("Friend"), "amigo"},
      {gettext("Custom"), "custom"}
    ]

  defp template_label(value), do: label_for(template_options(), value)

  defp precision_options,
    do: [{gettext("Exact position"), "exact"}, {gettext("City only"), "city"}]

  defp delay_options do
    [
      {gettext("Live"), "live"},
      {gettext("30 min behind"), "30min"},
      {gettext("At the end of the day"), "end_of_day"}
    ]
  end

  defp label_for(options, value),
    do: Enum.find_value(options, value, fn {label, v} -> v == value && label end)

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        template_options: template_options(),
        precision_options: precision_options(),
        delay_options: delay_options()
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">{gettext("People")}</h1>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Invite")}</h2>
        <.form
          for={@invite_form}
          id="invite-form"
          phx-submit="invite"
          class="flex flex-wrap items-end gap-2"
        >
          <.input
            field={@invite_form[:template]}
            type="select"
            label={gettext("Template")}
            options={@template_options}
          />
          <div class="flex-1">
            <.input field={@invite_form[:name_hint]} label={gettext("Name (optional)")} />
          </div>
          <button class="btn btn-primary">{gettext("Create link")}</button>
        </.form>
        <div :if={@new_link} id="new-link" class="rounded border p-3 text-sm break-all">
          <p class="font-medium">
            {gettext(
              "Link created (valid for 72 h, single use). Copy it now; it will not be shown again:"
            )}
          </p>
          <code>{@new_link}</code>
        </div>
      </section>

      <section :if={@invites != []} class="space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Open invites")}</h2>
        <ul id="open-invites" class="divide-y">
          <li :for={inv <- @invites} id={"invite-#{inv.id}"} class="flex items-center gap-2 py-2">
            <span class="flex-1">
              {if inv.user,
                do: gettext("New device: %{name}", name: inv.user.name),
                else: inv.name_hint || gettext("No name")}
              <span class="text-xs text-zinc-500">
                ({template_label(inv.template)}, {gettext("expires %{when} UTC",
                  when: Calendar.strftime(inv.expires_at, gettext("%d/%m %H:%M"))
                )})
              </span>
            </span>
            <button phx-click="revoke_invite" phx-value-id={inv.id} class="btn btn-ghost btn-sm">
              {gettext("Cancel")}
            </button>
          </li>
        </ul>
      </section>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Who has access")}</h2>
        <ul id="people" class="divide-y">
          <li :for={u <- @users} id={"person-#{u.id}"} data-status={u.status} class="py-2 space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <span class="flex-1 font-medium">
                {u.name}
                <span :if={u.status == "suspended"} class="text-xs text-red-600">{gettext("suspended")}</span>
              </span>
              <span class="text-xs text-zinc-500">{profile_summary(u)}</span>
            </div>
            <div class="flex flex-wrap gap-1">
              <button phx-click="device_link" phx-value-id={u.id} class="btn btn-ghost btn-xs">
                {gettext("Link for a new device")}
              </button>
              <%= if u.role != "owner" do %>
                <button phx-click="edit" phx-value-id={u.id} class="btn btn-ghost btn-xs">{gettext(
                  "Profile"
                )}</button>
                <button
                  :if={u.status == "active"}
                  phx-click="suspend"
                  phx-value-id={u.id}
                  class="btn btn-ghost btn-xs"
                >
                  {gettext("Suspend")}
                </button>
                <button
                  :if={u.status == "suspended"}
                  phx-click="reactivate"
                  phx-value-id={u.id}
                  class="btn btn-ghost btn-xs"
                >
                  {gettext("Reactivate")}
                </button>
                <button
                  phx-click="remove"
                  phx-value-id={u.id}
                  data-confirm={gettext("Remove %{name}? Their passkeys stop working.", name: u.name)}
                  class="btn btn-ghost btn-xs text-red-600"
                >
                  {gettext("Remove")}
                </button>
              <% end %>
            </div>
          </li>
        </ul>
      </section>

      <section :if={@editing} id="profile-editor" class="rounded border p-3 space-y-2">
        <h2 class="font-semibold">{gettext("Access profile of %{name}", name: @editing.name)}</h2>
        <.form for={@profile_form} id="profile-form" phx-submit="save_profile" class="space-y-2">
          <.input
            field={@profile_form[:location_precision]}
            type="select"
            label={gettext("Location")}
            options={@precision_options}
          />
          <.input
            field={@profile_form[:location_delay]}
            type="select"
            label={gettext("When")}
            options={@delay_options}
          />
          <.input
            field={@profile_form[:can_live_video]}
            type="checkbox"
            label={gettext("Live video")}
          />
          <.input field={@profile_form[:can_album]} type="checkbox" label={gettext("Album")} />
          <.input field={@profile_form[:can_chat]} type="checkbox" label={gettext("Chat")} />
          <div class="flex gap-2">
            <button class="btn btn-primary">{gettext("Save")}</button>
            <button type="button" phx-click="cancel_edit" class="btn btn-ghost">{gettext("Cancel")}</button>
          </div>
        </.form>
      </section>
    </Layouts.app>
    """
  end
end
