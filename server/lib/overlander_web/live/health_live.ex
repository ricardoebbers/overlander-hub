defmodule OverlanderWeb.HealthLive do
  @moduledoc """
  Health board: one tile per source with its main value and the age of its
  last reading. Updates at most once a second while readings arrive and
  re-ages tiles every few seconds.

  Below the tiles, the owner sees the ingest tokens (never their secret or
  hash) and revokes one (SG-04).
  """
  use OverlanderWeb, :live_view

  alias Overlander.Health
  alias Overlander.Telemetry
  alias Overlander.Telemetry.IngestTokens

  @reage_every_ms 5_000
  @refresh_window_ms 1_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Telemetry.subscribe()
      :timer.send_interval(@reage_every_ms, :reage)
    end

    {:ok,
     socket
     |> assign(:page_title, gettext("Health"))
     |> assign(:refresh_window, :closed)
     |> refresh()
     |> load_tokens()}
  end

  @impl true
  def handle_event("revoke_token", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.tokens, &(to_string(&1.id) == id)) do
      nil -> :ok
      token -> {:ok, _} = IngestTokens.revoke(socket.assigns.current_scope, token)
    end

    {:noreply, load_tokens(socket)}
  end

  # A burst of readings (a phone batch can hold 1000) reloads the board once
  # right away and once at the end of each second the burst lasts, so the
  # last reading still shows. :refresh_window is :closed (next reading
  # reloads now), :open (reloaded less than a second ago) or :missed (a
  # reading arrived since).
  @impl true
  def handle_info({:reading, _reading}, %{assigns: %{refresh_window: :closed}} = socket),
    do: {:noreply, refresh_and_open_window(socket)}

  def handle_info({:reading, _reading}, socket),
    do: {:noreply, assign(socket, :refresh_window, :missed)}

  def handle_info(:refresh_window_over, %{assigns: %{refresh_window: :missed}} = socket),
    do: {:noreply, refresh_and_open_window(socket)}

  def handle_info(:refresh_window_over, socket),
    do: {:noreply, assign(socket, :refresh_window, :closed)}

  def handle_info(:reage, socket), do: {:noreply, refresh(socket)}

  defp refresh_and_open_window(socket) do
    Process.send_after(self(), :refresh_window_over, @refresh_window_ms)
    socket |> assign(:refresh_window, :open) |> refresh()
  end

  defp refresh(socket), do: assign(socket, :tiles, Health.snapshot())

  defp load_tokens(socket),
    do: assign(socket, :tokens, IngestTokens.list(socket.assigns.current_scope))

  defp at(datetime), do: Calendar.strftime(datetime, gettext("%d/%m %H:%M"))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-xl font-semibold mb-4">{gettext("Source health")}</h1>
      <ul id="health-tiles" class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
        <li
          :for={tile <- @tiles}
          id={"tile-#{tile.source}"}
          data-status={tile.status}
          class={[
            "rounded-lg border p-3",
            tile.status == :fresh && "border-emerald-500/60",
            tile.status != :fresh && "border-zinc-300 text-zinc-400"
          ]}
        >
          <div class="flex items-center gap-2">
            <span class={[
              "inline-block size-2.5 rounded-full",
              tile.status == :fresh && "bg-emerald-500",
              tile.status != :fresh && "bg-zinc-400"
            ]} />
            <span class="font-medium">{label(tile.source)}</span>
          </div>
          <p class="mt-2 text-2xl tabular-nums">{tile.headline || "—"}</p>
          <p class="mt-1 text-sm">{age_text(tile)}</p>
        </li>
      </ul>

      <section :if={@tokens != []} class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Ingest tokens")}</h2>
        <ul id="ingest-tokens" class="divide-y">
          <li
            :for={t <- @tokens}
            id={"token-#{t.id}"}
            data-status={if(t.revoked_at, do: "revoked", else: "active")}
            class="flex flex-wrap items-center gap-2 py-2"
          >
            <div class="flex-1 min-w-0">
              <p class="font-medium break-words">
                {t.name} <code class="text-xs text-zinc-500">{t.device}</code>
              </p>
              <p class="text-xs text-zinc-500">
                {gettext("created %{when} UTC", when: at(t.inserted_at))} · {if t.last_used_at,
                  do: gettext("last used %{when} UTC", when: at(t.last_used_at)),
                  else: gettext("not used yet")}
              </p>
            </div>
            <span :if={t.revoked_at} class="text-xs text-red-600">
              {gettext("revoked %{when} UTC", when: at(t.revoked_at))}
            </span>
            <button
              :if={is_nil(t.revoked_at)}
              phx-click="revoke_token"
              phx-value-id={t.id}
              data-confirm={
                gettext("Revoke %{name}? Readings sent with it will be refused.", name: t.name)
              }
              class="btn btn-ghost btn-xs text-red-600"
            >
              {gettext("Revoke")}
            </button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  defp label("hub"), do: gettext("Car hub")
  defp label("dashcam"), do: gettext("Outside cameras")
  defp label("im4c"), do: gettext("Cabin camera")
  defp label("obd"), do: gettext("Car (OBD)")
  defp label("imu"), do: gettext("Motion sensor")
  defp label("starlink"), do: gettext("Starlink")
  defp label("bluetti"), do: gettext("Power station")
  defp label("iphone"), do: gettext("Phone")
  defp label(source), do: source

  @doc false
  def age_text(%Health.Tile{status: :never}), do: gettext("no data")

  def age_text(%Health.Tile{age_seconds: secs}) when secs < 60,
    do: gettext("seen %{n} s ago", n: secs)

  def age_text(%Health.Tile{age_seconds: secs}) when secs < 3600,
    do: gettext("seen %{n} min ago", n: div(secs, 60))

  def age_text(%Health.Tile{age_seconds: secs}),
    do: gettext("seen %{n} h ago", n: div(secs, 3600))
end
