defmodule OverlanderWeb.HealthLive do
  @moduledoc """
  Health board, a glance page (ADR 0014): a status band (green, yellow, red,
  grey) in one sentence, naming the sources stopped and late, over one tile
  per source (`CoreComponents.source_tile/1`, as on home) with its main value,
  the age of its last reading and, when it is yellow or red, a one-line reason
  and the next thing to check, across the row. Red tiles come first, then
  yellow, then green; grey sources (off on purpose or never seen) share one
  row of outlined statuses. Every status is a `CoreComponents.status/1`. The
  owner says whether the car is driving, parked or at the hotel; sources that
  are off on purpose in that state turn grey. Updates at most once a second
  while readings arrive and re-ages tiles every few seconds.

  After the tiles, border days still ahead whose required documents are
  missing or expire too early (read when the board opens), then the database
  backup's state (`Overlander.Backup.judge/2`): the latest day backed up, and
  yellow or red with the error when it fails.

  A yellow or red tile of a source that comes through the car hub has a
  restart button (ADR 0023): the hub restarts its own process for that source
  (the uplink for the hub's tile), never the device behind it. The tile then
  says the request was asked and whether the source came back within a
  minute.

  Last, closed until opened: the latest restart requests, who asked and the
  hub's reply, and the ingest tokens (never their secret or hash), which the
  owner revokes (SG-04).
  """
  use OverlanderWeb, :live_view

  alias Overlander.Backup
  alias Overlander.Health
  alias Overlander.Telemetry
  alias Overlander.Telemetry.IngestTokens
  alias Overlander.Trips
  alias OverlanderWeb.TripLive.Labels

  @reage_every_ms 5_000
  @refresh_window_ms 1_000

  # Problem tiles come first; within a level, contract order (the sort is stable).
  @worst_first %{red: 0, yellow: 1, green: 2}

  # A tile shows its latest restart request for this long; the list under the
  # tiles shows every request of that time, and at least the five latest.
  @restart_shown_seconds 300

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Telemetry.subscribe()
      Health.subscribe_restarts()
      :timer.send_interval(@reage_every_ms, :reage)
    end

    {:ok,
     socket
     |> assign(:page_title, gettext("Health"))
     |> assign(:refresh_window, :closed)
     |> assign(:document_gaps, Trips.document_gaps(socket.assigns.current_scope))
     |> refresh()
     |> load_tokens()}
  end

  @impl true
  def handle_event("set_expected_state", %{"state" => state}, socket) do
    _ = Health.set_expected_state(socket.assigns.current_scope, state)
    {:noreply, refresh(socket)}
  end

  def handle_event("revoke_token", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.tokens, &(to_string(&1.id) == id)) do
      nil -> :ok
      token -> {:ok, _} = IngestTokens.revoke(socket.assigns.current_scope, token)
    end

    {:noreply, load_tokens(socket)}
  end

  def handle_event("restart", %{"source" => source}, socket) do
    socket =
      case Health.request_restart(socket.assigns.current_scope, source) do
        {:ok, _request} -> socket
        {:error, reason} -> put_flash(socket, :error, restart_error(reason))
      end

    {:noreply, refresh(socket)}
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

  def handle_info(:restarts_changed, socket), do: {:noreply, refresh(socket)}

  defp refresh_and_open_window(socket) do
    Process.send_after(self(), :refresh_window_over, @refresh_window_ms)
    socket |> assign(:refresh_window, :open) |> refresh()
  end

  # The expected state is read again too, so every open board follows the
  # owner's latest choice within a few seconds.
  defp refresh(socket) do
    now = DateTime.utc_now()
    expected = Health.expected_state()
    tiles = Health.snapshot(expected, now)
    {grey_tiles, live_tiles} = Enum.split_with(tiles, &(&1.level == :grey))
    since = DateTime.add(now, -@restart_shown_seconds)
    restarts = Health.restart_requests(since, now)

    assign(socket,
      expected: expected,
      tiles: tiles,
      live_tiles: Enum.sort_by(live_tiles, &Map.fetch!(@worst_first, &1.level)),
      grey_tiles: grey_tiles,
      band: Health.band(tiles),
      backup: Backup.judge(Backup.status(), Date.utc_today()),
      restarts: restarts,
      tile_restarts: tile_restarts(restarts, since)
    )
  end

  # The latest recent request of each tile (the list is newest first).
  defp tile_restarts(restarts, since) do
    restarts
    |> Enum.filter(fn {request, _outcome} -> DateTime.after?(request.inserted_at, since) end)
    |> Enum.reverse()
    |> Map.new(fn {request, outcome} -> {request.source, outcome} end)
  end

  defp load_tokens(socket),
    do: assign(socket, :tokens, IngestTokens.list(socket.assigns.current_scope))

  defp at(datetime), do: Calendar.strftime(datetime, gettext("%d/%m %H:%M"))
  defp day(date), do: Calendar.strftime(date, gettext("%d/%m/%Y"))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>{gettext("Source health")}</.header>

      <%!-- A glance page (ADR 0014): the band, then the tiles worst first, so a
        problem's reason and next step come right under the band. --%>
      <div class="space-y-4">
        <.band id="health-band" level={@band} title={band_title(@band)}>
          <p :for={level <- [:red, :yellow]} :if={names_at(@tiles, level) != ""}>
            {names_line(level, names_at(@tiles, level))}
          </p>
        </.band>

        <ul
          :if={@live_tiles != []}
          id="health-tiles"
          class="grid grid-cols-[repeat(auto-fill,minmax(min(9rem,100%),1fr))] gap-4"
        >
          <.source_tile
            :for={tile <- @live_tiles}
            id={"tile-#{tile.source}"}
            title={label(tile.source)}
            tile={tile}
            class={tile.reason && "col-span-full"}
          >
            <p :if={tile.reason} class="font-medium">
              {reason_text(tile.reason, @expected)}
            </p>
            <p :if={tile.reason}>{action_text(tile)}</p>
            <p
              :for={outcome <- List.wrap(@tile_restarts[tile.source])}
              id={"restart-status-#{tile.source}"}
              role="status"
              data-outcome={outcome}
            >
              <.status level={outcome_level(outcome)}>{outcome_text(outcome)}</.status>
            </p>
            <button
              :if={Health.restartable?(tile)}
              id={"restart-#{tile.source}"}
              type="button"
              phx-click="restart"
              phx-value-source={tile.source}
              class="btn btn-sm btn-outline"
            >
              <.icon name="hero-arrow-path-mini" class="size-4" />
              {gettext("Restart on the car hub")}
            </button>
          </.source_tile>
        </ul>

        <ul :if={@grey_tiles != []} id="health-grey" class="flex flex-wrap gap-2">
          <li
            :for={tile <- @grey_tiles}
            id={"tile-#{tile.source}"}
            data-status={tile.status}
            data-level={tile.level}
          >
            <%!-- A source off on purpose may still report: its current value stays. --%>
            <.status level={:grey}>
              {label(tile.source)} ·
              <span class="font-normal">{reason_text(tile.reason, @expected)}</span>
              <span :if={tile.headline} class="tabular-nums">· {tile.headline}</span>
            </.status>
          </li>
        </ul>
      </div>

      <div
        id="expected-state"
        role="group"
        aria-labelledby="expected-state-label"
        class="flex flex-wrap items-center gap-2"
      >
        <span id="expected-state-label" class="text-sm font-medium">{gettext("The car is")}</span>
        <button
          :for={state <- Health.expected_states()}
          id={"expected-#{state}"}
          type="button"
          phx-click="set_expected_state"
          phx-value-state={state}
          aria-pressed={to_string(state == @expected)}
          class={["btn btn-sm", if(state == @expected, do: "btn-primary", else: "btn-outline")]}
        >
          <%!-- The chosen one is told by a check as well as its fill: by night
            the fill is a deep blue (ADR 0014, #231). --%>
          <.icon :if={state == @expected} name="hero-check-mini" class="size-4" />
          {state_label(state)}
        </button>
      </div>

      <%!-- A card with a status, like the backup's: not a look of its own. --%>
      <section
        :if={@document_gaps != []}
        id="document-gaps"
        role="alert"
        class="rounded-box border p-4 space-y-2"
      >
        <p>
          <.status level={:yellow}>{gettext("Documents for border days ahead")}</.status>
        </p>
        <ul class="space-y-2">
          <li :for={{trip, position, gaps} <- @document_gaps}>
            <.link navigate={~p"/trips/#{trip.id}"} class="link">{"#{trip.name} · #{Labels.day_heading(trip, position)}"}</.link>: {Enum.map_join(
              gaps,
              "; ",
              &Labels.gap/1
            )}
          </li>
        </ul>
      </section>

      <section
        id="backup"
        data-level={@backup.level}
        role="status"
        class="rounded-box border p-4 space-y-2"
      >
        <p>
          <.status level={@backup.level}>{backup_title(@backup.reason)}</.status>
        </p>
        <p :if={@backup.latest}>
          {gettext("Latest backup: %{date} (UTC)", date: day(@backup.latest))}
        </p>
        <p :if={@backup.error} class="break-words font-mono text-sm">{@backup.error}</p>
      </section>

      <%!-- Setup and history, after the glance and closed until asked for; it
        stays open across the board's reloads. --%>
      <details
        :if={@restarts != [] or @tokens != []}
        id="health-admin"
        phx-mounted={JS.ignore_attributes("open")}
        class="group border-t pt-2"
      >
        <summary class="flex min-h-11 cursor-pointer items-center gap-2">
          <.icon name="hero-chevron-right-mini" class="size-5 shrink-0 group-open:rotate-90" />
          <h2 class="font-medium">{gettext("Restart requests and ingest tokens")}</h2>
        </summary>

        <div class="space-y-8 pt-4">
          <section :if={@restarts != []} id="restart-requests" class="space-y-2">
            <h3 class="text-lg font-semibold">{gettext("Restart requests")}</h3>
            <ul class="divide-y">
              <li
                :for={{request, outcome} <- @restarts}
                id={"restart-request-#{request.id}"}
                data-outcome={outcome}
                class="py-2 space-y-1"
              >
                <p>
                  <.status level={outcome_level(outcome)}>{outcome_text(outcome)}</.status>
                </p>
                <p class="font-medium">{label(request.source)}</p>
                <p class="text-sm text-muted tabular-nums">
                  {gettext("asked %{when} UTC by %{who}",
                    when: at(request.inserted_at),
                    who: (request.user && request.user.name) || "—"
                  )}
                </p>
              </li>
            </ul>
          </section>

          <section :if={@tokens != []} class="space-y-2">
            <h3 class="text-lg font-semibold">{gettext("Ingest tokens")}</h3>
            <ul id="ingest-tokens" class="divide-y">
              <li
                :for={t <- @tokens}
                id={"token-#{t.id}"}
                data-status={if(t.revoked_at, do: "revoked", else: "active")}
                class="flex flex-wrap items-center gap-2 py-2"
              >
                <%!-- Wide enough to read on a phone: the action drops under it. --%>
                <div class="flex-1 min-w-[min(16rem,100%)]">
                  <p class="font-medium break-words">
                    {t.name} <code class="text-sm text-muted">{t.device}</code>
                  </p>
                  <p class="text-sm text-muted">
                    {gettext("created %{when} UTC", when: at(t.inserted_at))} · {if t.last_used_at,
                      do: gettext("last used %{when} UTC", when: at(t.last_used_at)),
                      else: gettext("not used yet")}
                  </p>
                </div>
                <.status :if={t.revoked_at} level={:grey}>
                  {gettext("revoked %{when} UTC", when: at(t.revoked_at))}
                </.status>
                <button
                  :if={is_nil(t.revoked_at)}
                  phx-click="revoke_token"
                  phx-value-id={t.id}
                  data-confirm={
                    gettext("Revoke %{name}? Readings sent with it will be refused.", name: t.name)
                  }
                  class="btn btn-ghost btn-sm"
                >
                  <.icon name="hero-trash" class="size-4" />
                  {gettext("Revoke")}
                </button>
              </li>
            </ul>
          </section>
        </div>
      </details>
    </Layouts.app>
    """
  end

  defp names_at(tiles, level),
    do: tiles |> Enum.filter(&(&1.level == level)) |> Enum.map_join(", ", &label(&1.source))

  defp names_line(:red, names), do: gettext("Not sending: %{names}", names: names)
  defp names_line(:yellow, names), do: gettext("Late: %{names}", names: names)

  defp label("hub"), do: gettext("Car hub")
  defp label("dashcam"), do: gettext("Outside cameras")
  defp label("im4c"), do: gettext("Cabin camera")
  defp label("obd"), do: gettext("Car (OBD)")
  defp label("imu"), do: gettext("Motion sensor")
  defp label("starlink"), do: gettext("Starlink")
  defp label("bluetti"), do: gettext("Power station")
  defp label("iphone"), do: gettext("Phone")
  defp label(source), do: source

  defp band_title(:green), do: gettext("Everything that should report is reporting")
  defp band_title(:yellow), do: gettext("Attention: late sources")
  defp band_title(:red), do: gettext("Problem: sources stopped sending")
  defp band_title(:grey), do: gettext("No source is reporting")

  defp backup_title(nil), do: gettext("Database backup up to date")

  defp backup_title(:failed),
    do: gettext("Database backup: the last attempt failed; it is retried every hour")

  defp backup_title(:overdue), do: gettext("Database backup: none for more than a day")
  defp backup_title(:checking), do: gettext("Database backup: checking the bucket")
  defp backup_title(:not_configured), do: gettext("Database backup is not set up on this server")

  defp state_label("driving"), do: gettext("Driving")
  defp state_label("parked"), do: gettext("Parked")
  defp state_label("hotel"), do: gettext("At the hotel")

  defp reason_text(:late, _expected), do: gettext("Later than usual")
  defp reason_text(:stopped, _expected), do: gettext("Stopped sending")
  defp reason_text(:hub_silent, _expected), do: gettext("The car hub is not sending")
  defp reason_text(:off, "parked"), do: gettext("Off while parked")
  defp reason_text(:off, "hotel"), do: gettext("Off at the hotel")
  defp reason_text(:no_data, _expected), do: gettext("Never seen")

  # Things a person checks; never a command to the car, the power station or
  # the cameras (FD-01).
  defp action_text(%Health.Tile{reason: :hub_silent}), do: gettext("Check the car hub first.")

  defp action_text(%Health.Tile{source: "hub"}),
    do: gettext("Check the hub's power and the car's internet connection.")

  defp action_text(%Health.Tile{source: "iphone"}),
    do: gettext("Open Overland on the phone and check that it is tracking and has signal.")

  defp action_text(%Health.Tile{source: "obd"}),
    do: gettext("Check that the OBD adapter is plugged in and the ignition is on.")

  defp action_text(%Health.Tile{source: "imu"}),
    do: gettext("Check the motion sensor's cable to the hub.")

  defp action_text(%Health.Tile{source: "starlink"}),
    do: gettext("Check that Starlink has power and a clear view of the sky.")

  defp action_text(%Health.Tile{source: "bluetti"}),
    do: gettext("Check that the power station is on and close to the hub.")

  defp action_text(%Health.Tile{source: source}) when source in ["dashcam", "im4c"],
    do: gettext("Check that the camera has power and is connected to the hub.")

  defp action_text(%Health.Tile{}), do: gettext("Check its power and connection.")

  defp restart_error(:not_connected),
    do: gettext("The car hub is not connected, so it cannot be asked. Try again once it is.")

  defp restart_error(:too_soon),
    do: gettext("A restart of this was asked less than a minute ago.")

  defp restart_error(:not_restartable),
    do: gettext("Only a late or stopped source of the car hub can be restarted.")

  defp restart_error(:forbidden), do: gettext("Only the owner can restart a part of the car hub.")

  defp outcome_level(:back), do: :green
  defp outcome_level(outcome) when outcome in [:asked, :restarted], do: :yellow
  defp outcome_level(_outcome), do: :red

  defp outcome_text(:asked), do: gettext("Restart asked; waiting for the car hub")
  defp outcome_text(:restarted), do: gettext("Restarted; waiting for fresh readings")
  defp outcome_text(:back), do: gettext("Came back after the restart")

  defp outcome_text(:not_back),
    do: gettext("No fresh reading within a minute of the restart")

  defp outcome_text(:no_answer), do: gettext("The car hub did not answer within a minute")

  defp outcome_text(:unknown_source),
    do: gettext("The car hub runs nothing by this name; nothing was restarted")

  defp outcome_text(:refused),
    do: gettext("The car hub refused the request; nothing was restarted")
end
