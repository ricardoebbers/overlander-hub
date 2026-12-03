defmodule OverlanderWeb.TripLive.StopPicker do
  @moduledoc """
  Address search and map above a stop form (AD-03). Tapping the map, dragging
  the marker or choosing a search result writes "lat, lon" into the form's
  coordinates field, and typing there moves the marker (the `StopMap` hook).
  The field stays the source of truth, so typing coordinates still works on
  its own (keyboard and screen readers).

  Assigns: `id`, `form_id` (DOM id of the stop form), `field` (its
  coordinates field) and `legs` (the leg or the day's legs the form is in,
  with their stops: the map draws their route under the marker, and again
  when they change). Optional `name_field` (the form's name field): a search
  result fills it with the place's name, and a point tapped, dragged to or
  typed with the name of the place there (`PlaceSearch.reverse/2`, #205),
  while it is empty or still holds a name filled in this way; a name the
  owner typed is never replaced.

  A component because its search state lives and dies with the open form; the
  search runs in `Overlander.Trips.PlaceSearch`, off the LiveView process.
  """
  use OverlanderWeb, :live_component

  alias Overlander.Trips.{Leg, PlaceSearch}

  @impl true
  def mount(socket),
    do: {:ok, assign(socket, query: "", status: nil, places: [], name_field: nil, naming: nil)}

  # A stop added or removed: a notice about the last point's name is stale.
  @impl true
  def update(assigns, socket) do
    socket =
      if stop_ids(assigns.legs) != stop_ids(socket.assigns[:legs] || []),
        do: assign(socket, naming: nil),
        else: socket

    {:ok, assign(socket, assigns)}
  end

  defp stop_ids(legs), do: for(leg <- legs, stop <- leg.stops, do: stop.id)

  @impl true
  def handle_event("search", params, socket) do
    # PlaceSearch checks the query; anything but text counts as empty.
    query = if is_binary(params["q"]), do: params["q"], else: ""

    {:noreply,
     socket
     |> assign(query: query, status: :searching, places: [], naming: nil)
     |> start_async(:search, fn -> PlaceSearch.search(query) end)}
  end

  # From the map hook: a point placed while the name field wants a name.
  def handle_event("name_at", %{"lat" => lat, "lon" => lon}, socket)
      when is_number(lat) and is_number(lon) do
    {lat, lon} = {lat / 1, lon / 1}

    {:noreply,
     socket
     |> assign(naming: :naming)
     |> start_async(:name_at, fn -> {lat, lon, PlaceSearch.reverse(lat, lon)} end)}
  end

  def handle_event("name_at", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:name_at, {:ok, {lat, lon, {:ok, name}}}, socket) do
    {:noreply,
     socket
     |> assign(naming: nil)
     |> push_event("stop-map:name", %{
       id: "#{socket.assigns.id}-map",
       lat: lat,
       lon: lon,
       name: stop_name(name)
     })}
  end

  def handle_async(:name_at, _none_or_failed, socket),
    do: {:noreply, assign(socket, naming: :none)}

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
                detail: %{lat: place.lat, lon: place.lon, name: stop_name(place.name)}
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
        phx-target={@myself}
        data-form={@form_id}
        data-field={@field.name}
        data-name-field={@name_field && @name_field.name}
        data-route={route_data(@legs)}
        role="region"
        aria-label={map_hint()}
        class="h-64 lg:h-96 rounded-box border isolate"
      >
      </div>
      <p class="text-xs text-base-content/70">{map_hint()}</p>
      <p :if={@naming} id={"#{@id}-naming"} role="status" class="text-sm">
        {naming_text(@naming)}
      </p>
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

  # A stop's name holds 120 characters: as many whole parts of the address
  # as fit, the place's own name first.
  defp stop_name(name) do
    name
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reduce_while("", fn part, short ->
      longer = if short == "", do: part, else: short <> ", " <> part
      if String.length(longer) <= 120, do: {:cont, longer}, else: {:halt, short}
    end)
    |> case do
      "" -> String.slice(name, 0, 120)
      short -> short
    end
  end

  defp naming_text(:naming), do: gettext("Finding the name of this place…")
  defp naming_text(:none), do: gettext("No name found for this place: type one.")

  defp map_hint,
    do: gettext("Map: tap or click to place the stop, drag the marker to move it.")

  defp status_text(:searching), do: gettext("Searching…")

  defp status_text(:none),
    do: gettext("No places found. Try other words or type the coordinates.")

  defp status_text(:invalid), do: gettext("Type at least 3 characters.")

  defp status_text(:unavailable),
    do: gettext("Search is unavailable right now. Try again or type the coordinates.")
end
