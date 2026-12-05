defmodule OverlanderWeb.HomeLive do
  @moduledoc """
  The dashboard everyone lands on after sign-in (PL-01, PL-02, US-02), a
  glance page (ADR 0014): a status band and, under it, a tile for the car,
  the internet, the power station and the phone, which a phone shows on its
  first screen; then the trip in progress, its day and whether it is on the
  road or parked by the plan, a map of the day's route and the last known
  position (one line instead when there is neither), and the day's legs.

  For the owner, the band ends with the one next step: an open alert to
  answer, else a late or stopped source to check on `/health`. Readers have
  neither page and see no next step.

  Everything else comes from `Overlander.Dashboard.view/1`, live and the same
  for everyone signed in (#153). Reloads every few seconds.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Dashboard
  alias Overlander.Health
  alias OverlanderWeb.AlertLabels

  @refresh_every_ms 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@refresh_every_ms, :refresh)

    {:ok, socket |> assign(page_title: gettext("Home")) |> refresh()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  # Open alerts are the owner's only (an empty list for a reader).
  defp refresh(socket) do
    view = Dashboard.view()

    assign(socket,
      view: view,
      band: Health.band(view.cards),
      alerts: Alerts.list_open(socket.assigns.current_scope)
    )
  end

  # What the map hook draws.
  defp map_data(view) do
    Jason.encode!(%{
      position: view.position && %{lat: view.position.lat, lon: view.position.lon},
      stops: for(leg <- view.legs, stop <- leg.stops, do: [stop.lat, stop.lon]),
      lines: Enum.map(view.legs, & &1.line)
    })
  end

  defp local(datetime, zone, format),
    do: datetime |> DateTime.shift_zone!(zone) |> Calendar.strftime(format)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>{gettext("Hello, %{name}", name: @current_scope.user.name)}</.header>

      <%!-- On a phone's first screen: the band, the next step in it and every
        tile, above the owner's bar; where the trip is comes after. --%>
      <div class="space-y-4">
        <%!-- The health board's look, about the tiles below only. --%>
        <.band id="dashboard-band" level={@band} title={band_title(@band, @view.cards)}>
          <.next_step alerts={@alerts} band={@band} owner?={Scope.owner?(@current_scope)} />
        </.band>

        <ul
          id="dashboard-cards"
          class="grid grid-cols-[repeat(auto-fill,minmax(min(9rem,100%),1fr))] gap-4"
        >
          <.source_tile
            :for={card <- @view.cards}
            id={"card-#{card.source}"}
            title={card_title(card.source)}
            tile={card}
          />
        </ul>
      </div>

      <section id="dashboard-trip" data-mode={@view.mode} class="space-y-2">
        <%= if @view.trip_name do %>
          <h2 class="text-xl font-semibold break-words">{@view.trip_name}</h2>
          <p :if={@view.day}>
            {day_line(@view.day)} · {mode_label(@view.mode)}
          </p>
          <p :if={!@view.day}>{gettext("Outside the planned days")}</p>
        <% else %>
          <p class="font-semibold">{gettext("No trip in progress")}</p>
        <% end %>
        <%!-- Shorter than a phone's screen, so a finger can still scroll past it. --%>
        <div
          :if={@view.position || @view.legs != []}
          id="dashboard-map"
          phx-hook="DashboardMap"
          phx-update="ignore"
          data-map={map_data(@view)}
          role="img"
          aria-label={gettext("Map of the day's route and the last known position")}
          class="h-64 sm:h-96 w-full rounded-box border"
        />
        <p id="dashboard-position" class="text-sm text-muted tabular-nums">
          <%= cond do %>
            <% @view.position -> %>
              {gettext("Last known position at %{time}",
                time: local(@view.position.at, @view.zone, gettext("%d/%m %H:%M"))
              )}
            <% @view.legs != [] -> %>
              {gettext("No position yet")}
            <% true -> %>
              {gettext("No position or route yet, so no map.")}
          <% end %>
        </p>
      </section>

      <section :if={@view.legs != []} id="dashboard-route" class="space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Today's route")}</h2>
        <ol class="space-y-4">
          <li :for={leg <- @view.legs} class="rounded-box border p-4">
            <p class="text-lg font-semibold break-words">{leg.name}</p>
            <ol class="mt-2 list-decimal pl-5">
              <li :for={stop <- leg.stops} class="break-words">{stop.name}</li>
            </ol>
          </li>
        </ol>
      </section>
    </Layouts.app>
    """
  end

  attr :alerts, :list, required: true
  attr :band, :atom, required: true
  attr :owner?, :boolean, required: true

  # The owner's one next step: the open alerts to answer, else
  # a late or stopped source to check on /health.
  # shortcut: with an open alert under a green band this line pushes the second
  # row of tiles' ages under the owner's bar on a phone, revisit with #257.
  defp next_step(%{alerts: [_ | _] = alerts} = assigns) do
    # Two messages, not a plural: one names the alert, the other counts them.
    text =
      case alerts do
        [alert] ->
          gettext("Answer the open alert: %{name}", name: AlertLabels.rule_name(alert.rule.key))

        _ ->
          gettext("Answer the %{count} open alerts", count: length(alerts))
      end

    assigns = assign(assigns, :text, text)

    ~H"""
    <p id="dashboard-next">
      <.link navigate={~p"/alerts"} class="link inline-flex min-h-11 items-center gap-1">
        <.icon name="hero-arrow-right-mini" class="size-5 shrink-0" />
        {@text}
      </.link>
    </p>
    """
  end

  defp next_step(%{owner?: true, band: band} = assigns) when band in [:yellow, :red] do
    ~H"""
    <p id="dashboard-next">
      <.link navigate={~p"/health"} class="link inline-flex min-h-11 items-center gap-1">
        <.icon name="hero-arrow-right-mini" class="size-5 shrink-0" />
        {gettext("See what to check on the health page")}
      </.link>
    </p>
    """
  end

  defp next_step(assigns), do: ~H""

  defp day_line(%{position: position, date: date, title: title}) do
    [
      gettext("Day %{n}", n: position),
      Calendar.strftime(date, gettext("%d/%m/%Y")),
      title
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp mode_label(:road), do: gettext("On the road, by the plan")
  defp mode_label(:parked), do: gettext("Parked, by the plan")

  # Only the cards: the hub, cameras and motion sensor are on /health, for the owner.
  defp band_title(:green, _cards),
    do: gettext("Nothing wrong with the car, internet, power or phone")

  defp band_title(:grey, _cards),
    do: gettext("Car, internet, power and phone are not reporting")

  defp band_title(level, cards) do
    names =
      cards |> Enum.filter(&(&1.level == level)) |> Enum.map_join(", ", &card_title(&1.source))

    case level do
      :yellow -> gettext("Late: %{names}", names: names)
      :red -> gettext("Not sending: %{names}", names: names)
    end
  end

  defp card_title("obd"), do: gettext("Car")
  defp card_title("starlink"), do: gettext("Internet")
  defp card_title("bluetti"), do: gettext("Power")
  defp card_title("iphone"), do: gettext("Phone")
end
