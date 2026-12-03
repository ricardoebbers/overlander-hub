defmodule OverlanderWeb.TripLive.StopPicker do
  @moduledoc """
  Address search and map above a stop form (AD-03). Tapping the map, dragging
  the marker or choosing a search result writes "lat, lon" into the form's
  coordinates field, and typing there moves the marker (the `StopMap` hook).
  The field stays the source of truth, so typing coordinates still works on
  its own (keyboard and screen readers).

  Assigns: `id`, `form_id` (DOM id of the stop form), `field` (its
  coordinates field) and `legs` (the leg or the day's legs the form is in,
  with their stops: the map draws their route under the marker).

  A component because its search state lives and dies with the open form; the
  search runs in `Overlander.Trips.PlaceSearch`, off the LiveView process.
  """
  use OverlanderWeb, :live_component

  alias Overlander.Trips.{Leg, PlaceSearch}

  @impl true
  def mount(socket), do: {:ok, assign(socket, query: "", status: nil, places: [])}

  @impl true
  def handle_event("search", params, socket) do
    # PlaceSearch checks the query; anything but text counts as empty.
    query = if is_binary(params["q"]), do: params["q"], else: ""

    {:noreply,
     socket
     |> assign(query: query, status: :searching, places: [])
     |> start_async(:search, fn -> PlaceSearch.search(query) end)}
  end

  @impl true
  def handle_async(:search, {:ok, {:ok, []}}, socket),
    do: {:noreply, assign(socket, status: :none)}

  def handle_async(:search, {:ok, {:ok, places}}, socket),
    do: {:noreply, assign(socket, status: :found, places: places)}

  def handle_async(:search, {:ok, {:error, :invalid_query}}, socket),
    do: {:noreply, assign(socket, status: :invalid)}

  def handle_async(:search, _failed, socket),
    do: {:noreply, assign(socket, status: :unavailable)}

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="space-y-2">
      <form id={"#{@id}-search"} phx-submit="search" phx-target={@myself} role="search">
        <div class="flex items-end gap-2">
          <div class="flex-1">
            <.input
              id={"#{@id}-query"}
              name="q"
              type="search"
              value={@query}
              label={gettext("Find a place or address")}
              maxlength="200"
              autocomplete="off"
            />
          </div>
          <button class="btn btn-sm mb-2" phx-disable-with={gettext("Searching…")}>
            {gettext("Search")}
          </button>
        </div>
      </form>
      <p :if={@status not in [nil, :found]} id={"#{@id}-status"} role="status" class="text-sm">
        {status_text(@status)}
      </p>
      <ul :if={@places != []} id={"#{@id}-places"} class="space-y-1 text-sm">
        <li :for={place <- @places}>
          <button
            type="button"
            phx-click={
              JS.dispatch("stop-map:pick",
                to: "##{@id}-map",
                detail: %{lat: place.lat, lon: place.lon}
              )
            }
            class="link min-h-11 text-left"
          >
            {place.name}
          </button>
        </li>
      </ul>
      <p :if={@places != []} class="text-xs text-base-content/70">
        {gettext("Search by Nominatim, data © OpenStreetMap contributors.")}
      </p>
      <div
        id={"#{@id}-map"}
        phx-hook="StopMap"
        phx-update="ignore"
        data-form={@form_id}
        data-field={@field.name}
        data-route={route_data(@legs)}
        role="region"
        aria-label={map_hint()}
        class="h-64 lg:h-96 rounded-box border isolate [&_.leaflet-bar_a]:size-11! [&_.leaflet-bar_a]:leading-11!"
      >
      </div>
      <p class="text-xs text-base-content/70">{map_hint()}</p>
    </div>
    """
  end

  # Along the road once it is known (#145), else straight between the stops.
  defp route_data(legs) do
    Jason.encode!(%{
      stops: for(leg <- legs, stop <- leg.stops, do: [stop.lat, stop.lon]),
      lines: for(leg <- legs, do: Leg.road(leg) || Enum.map(leg.stops, &[&1.lat, &1.lon]))
    })
  end

  defp map_hint,
    do: gettext("Map: tap or click to place the stop, drag the marker to move it.")

  defp status_text(:searching), do: gettext("Searching…")

  defp status_text(:none),
    do: gettext("No places found. Try other words or type the coordinates.")

  defp status_text(:invalid), do: gettext("Type at least 3 characters.")

  defp status_text(:unavailable),
    do: gettext("Search is unavailable right now. Try again or type the coordinates.")
end
