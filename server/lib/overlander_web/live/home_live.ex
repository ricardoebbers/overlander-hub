defmodule OverlanderWeb.HomeLive do
  @moduledoc """
  The dashboard everyone lands on after sign-in (PL-01, PL-02, US-02): a
  status band (the trip in progress, its day, on the road or parked by the
  plan), a map of
  the day's route and the last known position, the day's legs, and cards for
  the car, the internet, the power station and the phone.

  Everything comes from `Overlander.Dashboard.view/1`, live and the same for
  everyone signed in (#153). Reloads every few seconds.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Dashboard
  alias Overlander.Health
  alias OverlanderWeb.HealthLive

  @refresh_every_ms 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@refresh_every_ms, :refresh)

    {:ok, socket |> assign(page_title: gettext("Home")) |> refresh()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    view = Dashboard.view()
    assign(socket, view: view, band: Health.band(view.cards))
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

      <%!-- The health board's look, about the cards below only. --%>
      <section
        id="dashboard-band"
        role="status"
        data-mode={@view.mode}
        data-level={@band}
        class="rounded-box border p-4 space-y-2"
      >
        <.status level={@band} class="text-base">{band_title(@band, @view.cards)}</.status>
        <%= if @view.trip_name do %>
          <p class="font-semibold break-words">{@view.trip_name}</p>
          <p :if={@view.day}>
            {day_line(@view.day)} · {mode_label(@view.mode)}
          </p>
          <p :if={!@view.day}>{gettext("Outside the planned days")}</p>
        <% else %>
          <p class="font-semibold">{gettext("No trip in progress")}</p>
        <% end %>
      </section>

      <section class="space-y-2">
        <div
          id="dashboard-map"
          phx-hook="DashboardMap"
          phx-update="ignore"
          data-map={map_data(@view)}
          role="img"
          aria-label={gettext("Map of the day's route and the last known position")}
          class="h-72 sm:h-96 w-full rounded-box border"
        />
        <p id="dashboard-position" class="text-sm text-muted tabular-nums">
          <%= if @view.position do %>
            {gettext("Last known position at %{time}",
              time: local(@view.position.at, @view.zone, gettext("%d/%m %H:%M"))
            )}
          <% else %>
            {gettext("No position yet")}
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

      <ul
        id="dashboard-cards"
        class="grid grid-cols-[repeat(auto-fill,minmax(min(9rem,100%),1fr))] gap-4"
      >
        <li
          :for={card <- @view.cards}
          id={"card-#{card.source}"}
          data-level={card.level}
          class="rounded-box border p-4 space-y-2"
        >
          <p class="text-lg font-semibold">{card_title(card.source)}</p>
          <.status level={card.level}>{HealthLive.level_word(card)}</.status>
          <p class="text-4xl font-semibold tabular-nums break-words">{card.headline || "—"}</p>
          <p class="text-sm text-muted tabular-nums">{HealthLive.age_text(card)}</p>
        </li>
      </ul>
    </Layouts.app>
    """
  end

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
