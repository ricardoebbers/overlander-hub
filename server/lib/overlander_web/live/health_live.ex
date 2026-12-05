defmodule OverlanderWeb.HealthLive do
  @moduledoc """
  Health board: a status band (green, yellow, red, grey) in one sentence over
  one tile per source with its main value, the age of its last reading and,
  when it is yellow or red, a one-line reason and the next thing to check.
  Red tiles come first, then yellow, then green; grey sources (off on purpose
  or never seen) share one row of outlined statuses. Every status is a
  `CoreComponents.status/1`. The owner says whether the car is driving,
  parked or at the hotel; sources that are off on purpose in that state turn
  grey. Updates at most once a second while readings arrive and re-ages tiles
  every few seconds.

  Under the band, the database backup's state (`Overlander.Backup.judge/2`):
  the latest day backed up, and yellow or red with the error when it fails.

  Above the tiles, border days still ahead whose required documents are
  missing or expire too early (read when the board opens). Below the tiles,
  the owner sees the ingest tokens (never their secret or
  hash) and revokes one (SG-04).

  A yellow or red tile of a source that comes through the car hub has a
  restart button (ADR 0023): the hub restarts its own process for that source
  (the uplink for the hub's tile), never the device behind it. The tile then
  says the request was asked and whether the source came back within a
  minute; the latest requests, who asked and the hub's reply are listed under
  the tiles.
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

      <section
        id="health-band"
        data-level={@band}
        role="status"
        class="rounded-box border p-4 space-y-2"
      >
        <.status level={@band} class="text-base">{band_title(@band)}</.status>
        <p :if={@band in [:yellow, :red]}>
          {@tiles |> Enum.filter(&(&1.level == @band)) |> Enum.map_join(", ", &label(&1.source))}
        </p>
      </section>

      <section
        id="backup"
        data-level={@backup.level}
        role="status"
        class="rounded-box border p-4 space-y-2"
      >
        <.status level={@backup.level}>{backup_title(@backup.reason)}</.status>
        <p :if={@backup.latest}>
          {gettext("Latest backup: %{date} (UTC)", date: day(@backup.latest))}
        </p>
        <p :if={@backup.error} class="break-words font-mono text-sm">{@backup.error}</p>
      </section>

      <section
        :if={@document_gaps != []}
        id="document-gaps"
        role="alert"
        class="rounded-lg border-l-8 border-warning bg-warning/15 p-4 space-y-2"
      >
        <p class="text-lg font-semibold">{gettext("Documents for border days ahead")}</p>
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

      <ul :if={@live_tiles != []} id="health-tiles" class="grid grid-cols-1 sm:grid-cols-2 gap-4">
        <li
          :for={tile <- @live_tiles}
          id={"tile-#{tile.source}"}
          data-status={tile.status}
          data-level={tile.level}
          class="rounded-box border p-4 space-y-2"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <span class="text-lg font-semibold">{label(tile.source)}</span>
            <.status level={tile.level}>{level_word(tile)}</.status>
          </div>
          <p class="text-4xl font-semibold tabular-nums">{tile.headline || "—"}</p>
          <p class="text-sm text-muted tabular-nums">{age_text(tile)}</p>
          <p :if={tile.reason} class="font-medium">
            {reason_text(tile.reason, @expected)}
          </p>
          <p :if={tile.reason}>{action_text(tile)}</p>
          <p
            :for={outcome <- List.wrap(@tile_restarts[tile.source])}
            id={"restart-status-#{tile.source}"}
            role="status"
            data-outcome={outcome}
            class="pt-1"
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
        </li>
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

      <section :if={@restarts != []} id="restart-requests" class="space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Restart requests")}</h2>
        <ul class="divide-y">
          <li
            :for={{request, outcome} <- @restarts}
            id={"restart-request-#{request.id}"}
            data-outcome={outcome}
            class="flex flex-wrap items-center gap-2 py-2"
          >
            <div class="flex-1 min-w-0">
              <p class="font-medium">{label(request.source)}</p>
              <p class="text-sm text-muted">
                {gettext("asked %{when} UTC by %{who}",
                  when: at(request.inserted_at),
                  who: (request.user && request.user.name) || "—"
                )}
              </p>
            </div>
            <.status level={outcome_level(outcome)}>{outcome_text(outcome)}</.status>
          </li>
        </ul>
      </section>

      <section :if={@tokens != []} class="space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Ingest tokens")}</h2>
        <ul id="ingest-tokens" class="divide-y">
          <li
            :for={t <- @tokens}
            id={"token-#{t.id}"}
            data-status={if(t.revoked_at, do: "revoked", else: "active")}
            class="flex flex-wrap items-center gap-2 py-2"
          >
            <div class="flex-1 min-w-0">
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

  # level_word/1 and age_text/1 also draw the dashboard's cards
  # (`OverlanderWeb.HomeLive`).
  @doc false
  def level_word(%Health.Tile{level: :green}), do: gettext("OK")
  def level_word(%Health.Tile{level: :yellow}), do: gettext("Late")
  def level_word(%Health.Tile{level: :red}), do: gettext("Stopped")
  def level_word(%Health.Tile{reason: :off}), do: gettext("Off")
  def level_word(%Health.Tile{reason: :no_data}), do: gettext("Never seen")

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

  @doc false
  def age_text(%Health.Tile{status: :never}), do: gettext("no data")

  def age_text(%Health.Tile{age_seconds: secs}) when secs < 60,
    do: gettext("seen %{n} s ago", n: secs)

  def age_text(%Health.Tile{age_seconds: secs}) when secs < 3600,
    do: gettext("seen %{n} min ago", n: div(secs, 60))

  def age_text(%Health.Tile{age_seconds: secs}),
    do: gettext("seen %{n} h ago", n: div(secs, 3600))
end
