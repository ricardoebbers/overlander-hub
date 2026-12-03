defmodule OverlanderWeb.HomeLive do
  @moduledoc """
  The dashboard everyone lands on after sign-in (PL-01, PL-02, US-02): a
  status band (the trip in progress, its day, on the road or parked by the
  plan, and how far behind and how precise this person's view is), a map of
  the day's route and the last known position, the day's legs, and cards for
  the car, the internet, the power station and the phone.

  Everything comes from `Overlander.Dashboard.view/2`, which applies the
  person's access profile on the server: this view never holds an exact or
  live position the profile does not allow. Reloads every few seconds, which
  also moves a delayed view along.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Accounts.Scope
  alias Overlander.Dashboard
  alias OverlanderWeb.HealthLive

  @refresh_every_ms 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@refresh_every_ms, :refresh)

    {:ok, socket |> assign(page_title: gettext("Home")) |> refresh()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket),
    do: assign(socket, :view, Dashboard.view(socket.assigns.current_scope))

  # What the map hook draws, in the precision the view already has.
  defp map_data(view) do
    Jason.encode!(%{
      precision: view.precision,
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
      <h1 class="text-2xl font-semibold mb-4">
        {gettext("Hello, %{name}", name: @current_scope.user.name)}
      </h1>

      <section
        id="dashboard-band"
        role="status"
        data-mode={@view.mode}
        class="rounded-lg border-l-8 border-primary bg-primary/10 p-3 mb-4 space-y-1"
      >
        <%= if @view.trip_name do %>
          <p class="font-semibold break-words">{@view.trip_name}</p>
          <p :if={@view.day} class="text-sm">
            {day_line(@view.day)} · {mode_label(@view.mode)}
          </p>
          <p :if={!@view.day} class="text-sm">{gettext("Outside the planned days")}</p>
        <% else %>
          <p class="font-semibold">{gettext("No trip in progress")}</p>
        <% end %>
        <p id="dashboard-view" class="text-sm">
          {delay_text(@view)} · {precision_text(@view.precision)}
        </p>
      </section>

      <section class="mb-4 space-y-2">
        <div
          id="dashboard-map"
          phx-hook="DashboardMap"
          phx-update="ignore"
          data-map={map_data(@view)}
          role="img"
          aria-label={gettext("Map of the day's route and the last known position")}
          class="h-72 sm:h-96 w-full rounded-lg border border-base-300"
        />
        <p id="dashboard-position" class="text-sm">
          <%= if @view.position do %>
            {gettext("Last known position at %{time}",
              time: local(@view.position.at, @view.zone, gettext("%d/%m %H:%M"))
            )}
          <% else %>
            {gettext("No position yet")}
          <% end %>
        </p>
      </section>

      <section :if={@view.legs != []} id="dashboard-route" class="mb-4">
        <h2 class="text-lg font-semibold mb-2">{gettext("Today's route")}</h2>
        <ol class="space-y-2">
          <li :for={leg <- @view.legs} class="rounded-lg border border-base-300 p-3">
            <p class="font-medium break-words">{leg.name}</p>
            <ol :if={@view.precision == "exact"} class="mt-1 text-sm list-decimal pl-5">
              <li :for={stop <- leg.stops} class="break-words">{stop.name}</li>
            </ol>
          </li>
        </ol>
      </section>

      <ul id="dashboard-cards" class="grid grid-cols-2 lg:grid-cols-4 gap-3 mb-6">
        <li
          :for={card <- @view.cards}
          id={"card-#{card.source}"}
          data-level={card.level}
          class="rounded-lg border border-base-300 p-3"
        >
          <div class="flex items-center gap-2">
            <span class={[
              "inline-block size-2.5 shrink-0 rounded-full",
              HealthLive.dot_class(card.level)
            ]} />
            <span class="font-medium">{card_title(card.source)}</span>
          </div>
          <p class="mt-1 text-xs font-semibold uppercase">{HealthLive.level_word(card)}</p>
          <p class="mt-2 text-2xl tabular-nums">{card.headline || "—"}</p>
          <p class="text-sm">{HealthLive.age_text(card)}</p>
        </li>
      </ul>

      <ul :if={Scope.owner?(@current_scope)} class="list-disc pl-5">
        <li><.link navigate={~p"/trips"} class="link">{gettext("Trips")}</.link></li>
        <li><.link navigate={~p"/health"} class="link">{gettext("Source health")}</.link></li>
        <li><.link navigate={~p"/people"} class="link">{gettext("People and invites")}</.link></li>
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

  defp delay_text(%{delay: "live"}), do: gettext("Live")

  defp delay_text(%{delay: "30min"} = view),
    do: gettext("30 min behind: as of %{time}", time: local(view.as_of, view.zone, "%H:%M"))

  defp delay_text(%{delay: "end_of_day"} = view),
    do:
      gettext("As of the end of %{date}",
        date: local(view.as_of, view.zone, gettext("%d/%m/%Y"))
      )

  defp precision_text("exact"), do: gettext("exact position")
  defp precision_text("city"), do: gettext("city-level position (about 11 km)")

  defp card_title("obd"), do: gettext("Car")
  defp card_title("starlink"), do: gettext("Internet")
  defp card_title("bluetti"), do: gettext("Power")
  defp card_title("iphone"), do: gettext("Phone")
end
