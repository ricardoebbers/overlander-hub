defmodule OverlanderWeb.PeopleLive do
  @moduledoc """
  Owner's page for people and invites (US-01..US-03, NT-05): invite with a
  template, see open links, edit access profiles, suspend, remove, and make a
  link that adds a passkey on a new device.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Accounts
  alias Overlander.Accounts.User

  @template_options [{"Esposa", "esposa"}, {"Amigo", "amigo"}, {"Personalizado", "custom"}]
  @precision_options [{"Posição exata", "exact"}, {"Só a cidade", "city"}]
  @delay_options [
    {"Ao vivo", "live"},
    {"Com 30 min de atraso", "30min"},
    {"No fim do dia", "end_of_day"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Pessoas", new_link: nil, editing: nil, profile_form: nil)
     |> assign(invite_form: to_form(%{"template" => "amigo", "name_hint" => ""}, as: :invite))
     |> load()}
  end

  @impl true
  def handle_event("invite", %{"invite" => params}, socket) do
    case Accounts.create_reader_invite(socket.assigns.current_scope, params) do
      {:ok, raw, _invite} ->
        {:noreply, socket |> assign(new_link: invite_url(raw)) |> load()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Não foi possível criar o convite.")}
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
         |> put_flash(:info, "Perfil atualizado.")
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
      {:error, _} -> {:noreply, put_flash(socket, :error, "Ação não permitida.")}
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    assign(socket, users: Accounts.list_users(scope), invites: Accounts.list_open_invites(scope))
  end

  defp invite_url(raw), do: url(~p"/convite/#{raw}")

  defp profile_summary(%User{role: "owner"}), do: "Dono"

  defp profile_summary(user) do
    [
      if(user.location_precision == "exact", do: "posição exata", else: "só cidade"),
      label_for(@delay_options, user.location_delay) |> String.downcase(),
      user.can_live_video && "vídeo",
      user.can_album && "álbum",
      user.can_chat && "chat"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp label_for(options, value),
    do: Enum.find_value(options, value, fn {label, v} -> v == value && label end)

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        template_options: @template_options,
        precision_options: @precision_options,
        delay_options: @delay_options
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">Pessoas</h1>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">Convidar</h2>
        <.form
          for={@invite_form}
          id="invite-form"
          phx-submit="invite"
          class="flex flex-wrap items-end gap-2"
        >
          <.input
            field={@invite_form[:template]}
            type="select"
            label="Modelo"
            options={@template_options}
          />
          <div class="flex-1">
            <.input field={@invite_form[:name_hint]} label="Nome (opcional)" />
          </div>
          <button class="btn btn-primary">Criar link</button>
        </.form>
        <div :if={@new_link} id="new-link" class="rounded border p-3 text-sm break-all">
          <p class="font-medium">
            Link criado (vale 72 h, uso único). Copie agora; ele não aparece de novo:
          </p>
          <code>{@new_link}</code>
        </div>
      </section>

      <section :if={@invites != []} class="space-y-2">
        <h2 class="text-lg font-semibold">Convites abertos</h2>
        <ul id="open-invites" class="divide-y">
          <li :for={inv <- @invites} id={"invite-#{inv.id}"} class="flex items-center gap-2 py-2">
            <span class="flex-1">
              {if inv.user, do: "Novo aparelho: #{inv.user.name}", else: inv.name_hint || "Sem nome"}
              <span class="text-xs text-zinc-500">
                ({inv.template}, expira {Calendar.strftime(inv.expires_at, "%d/%m %H:%M")} UTC)
              </span>
            </span>
            <button phx-click="revoke_invite" phx-value-id={inv.id} class="btn btn-ghost btn-sm">
              Cancelar
            </button>
          </li>
        </ul>
      </section>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">Quem tem acesso</h2>
        <ul id="people" class="divide-y">
          <li :for={u <- @users} id={"person-#{u.id}"} data-status={u.status} class="py-2 space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <span class="flex-1 font-medium">
                {u.name}
                <span :if={u.status == "suspended"} class="text-xs text-red-600">suspenso</span>
              </span>
              <span class="text-xs text-zinc-500">{profile_summary(u)}</span>
            </div>
            <div class="flex flex-wrap gap-1">
              <button phx-click="device_link" phx-value-id={u.id} class="btn btn-ghost btn-xs">
                Link para novo aparelho
              </button>
              <%= if u.role != "owner" do %>
                <button phx-click="edit" phx-value-id={u.id} class="btn btn-ghost btn-xs">Perfil</button>
                <button
                  :if={u.status == "active"}
                  phx-click="suspend"
                  phx-value-id={u.id}
                  class="btn btn-ghost btn-xs"
                >
                  Suspender
                </button>
                <button
                  :if={u.status == "suspended"}
                  phx-click="reactivate"
                  phx-value-id={u.id}
                  class="btn btn-ghost btn-xs"
                >
                  Reativar
                </button>
                <button
                  phx-click="remove"
                  phx-value-id={u.id}
                  data-confirm={"Remover #{u.name}? As passkeys dele deixam de funcionar."}
                  class="btn btn-ghost btn-xs text-red-600"
                >
                  Remover
                </button>
              <% end %>
            </div>
          </li>
        </ul>
      </section>

      <section :if={@editing} id="profile-editor" class="rounded border p-3 space-y-2">
        <h2 class="font-semibold">Perfil de acesso de {@editing.name}</h2>
        <.form for={@profile_form} id="profile-form" phx-submit="save_profile" class="space-y-2">
          <.input
            field={@profile_form[:location_precision]}
            type="select"
            label="Localização"
            options={@precision_options}
          />
          <.input
            field={@profile_form[:location_delay]}
            type="select"
            label="Quando"
            options={@delay_options}
          />
          <.input field={@profile_form[:can_live_video]} type="checkbox" label="Vídeo ao vivo" />
          <.input field={@profile_form[:can_album]} type="checkbox" label="Álbum" />
          <.input field={@profile_form[:can_chat]} type="checkbox" label="Chat" />
          <div class="flex gap-2">
            <button class="btn btn-primary">Salvar</button>
            <button type="button" phx-click="cancel_edit" class="btn btn-ghost">Cancelar</button>
          </div>
        </.form>
      </section>
    </Layouts.app>
    """
  end
end
