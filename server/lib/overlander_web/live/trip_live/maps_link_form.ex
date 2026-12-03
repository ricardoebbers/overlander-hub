defmodule OverlanderWeb.TripLive.MapsLinkForm do
  @moduledoc """
  A day's leg from a Google Maps share link (#104), in the trip editor. The
  owner pastes the link and sees its stops: each name and position, what the
  address search found for a point the link gives only by name, and a point
  that could not be placed with an empty position to type in or leave out.
  Nothing is saved until they confirm; then the leg and its kept stops go in
  together, in order (`Trips.add_leg_with_stops/4`), the first a start, the
  last an end and the others rests (a lone stop is a rest).

  Assigns: `id`, `trip`, `day` and `current_scope`, and optionally `link`, a
  link shared from the phone (`TripLive.Share`, #105), read as soon as the
  form is connected. Tells the page `{#{inspect(__MODULE__)}, :saved}` once
  the leg is saved, or `:gone` when the day (nil: none chosen) is not there
  to save to; Cancel is the page's own.

  A component because its state lives and dies with the open form; the link
  is read off the LiveView process (`Overlander.Trips.MapsLink`).
  """
  use OverlanderWeb, :live_component

  alias Overlander.Trips
  alias Overlander.Trips.{Day, Leg, MapsLink, Stop}

  @impl true
  def mount(socket), do: {:ok, assign(socket, link: "", status: nil, rows: nil, leg_form: nil)}

  # A link handed in by the page is read once, while nothing else was; the
  # form keeps what the owner does with it afterwards.
  @impl true
  def update(%{link: link} = assigns, %{assigns: %{link: "", status: nil}} = socket)
      when link != "" do
    {:ok, socket |> assign(Map.delete(assigns, :link)) |> read(link)}
  end

  def update(assigns, socket), do: {:ok, assign(socket, Map.delete(assigns, :link))}

  @impl true
  def handle_event("read", params, socket) do
    # MapsLink checks the link; anything but text is no link.
    link = if is_binary(params["link"]), do: params["link"], else: ""
    {:noreply, read(socket, link)}
  end

  # A late submit after the preview went away does nothing.
  def handle_event("save", _params, %{assigns: %{rows: nil}} = socket), do: {:noreply, socket}

  def handle_event("save", params, socket) do
    %{rows: rows, trip: trip, day: day, current_scope: scope} = socket.assigns
    sent = if is_map(params["stops"]), do: params["stops"], else: %{}
    leg_attrs = if is_map(params["leg"]), do: Map.take(params["leg"], ["name"]), else: %{}

    # Only the rows on show, by their index; each keeps or leaves out its stop.
    attrs = for {_row, i} <- Enum.with_index(rows), do: row_attrs(sent[to_string(i)])
    kept = for {attrs, false} <- attrs, do: attrs
    kept = Enum.zip_with(kept, kinds(length(kept)), &Map.put(&1, "kind", &2))

    with [_ | _] <- kept,
         %Day{} = day <- day && Trips.get_item(trip, :day, day.id),
         {:ok, _leg} <- Trips.add_leg_with_stops(scope, day, leg_attrs, kept) do
      send(self(), {__MODULE__, :saved})
      {:noreply, socket}
    else
      # Removed meanwhile (another tab), or no longer the owner's to change.
      gone when gone in [nil, {:error, :forbidden}] ->
        send(self(), {__MODULE__, :gone})
        {:noreply, socket}

      # Every row's errors, not only the first the save met, and what was sent.
      result ->
        id = socket.assigns.id

        {:noreply,
         assign(socket,
           status: if(result == [], do: {:error, :none_kept}),
           leg_form: leg_form(id, leg_attrs, :insert),
           rows: Enum.zip_with(rows, attrs, &checked_row(&1, &2, id))
         )}
    end
  end

  defp read(socket, link) do
    socket
    |> assign(link: link, status: :reading)
    |> start_async(:read, fn ->
      with {:ok, points} <- MapsLink.read(link), do: {:ok, MapsLink.place(points)}
    end)
  end

  @impl true
  def handle_async(:read, {:ok, {:ok, points}}, socket) do
    id = socket.assigns.id

    rows =
      for {point, i} <- Enum.with_index(points) do
        attrs = %{"name" => point.name, "coordinates" => Stop.coordinates_text(point)}
        %{index: i, found: point.found, skip: false, form: stop_form(id, i, attrs, nil)}
      end

    {:noreply,
     assign(socket,
       status: nil,
       rows: rows,
       leg_form: leg_form(id, %{"name" => leg_name(points)}, nil)
     )}
  end

  def handle_async(:read, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, status: {:error, reason})}

  def handle_async(:read, _failed, socket),
    do: {:noreply, assign(socket, status: {:error, :unavailable})}

  defp row_attrs(sent) when is_map(sent),
    do: {Map.take(sent, ["name", "coordinates"]), sent["skip"] == "true"}

  defp row_attrs(_sent), do: {%{}, false}

  defp kinds(1), do: ["rest"]
  defp kinds(n) when n > 1, do: ["start"] ++ List.duplicate("rest", n - 2) ++ ["end"]
  defp kinds(_n), do: []

  defp checked_row(row, {attrs, skip}, id) do
    action = if skip, do: nil, else: :insert
    %{row | skip: skip, form: stop_form(id, row.index, attrs, action)}
  end

  # Kind is set on save from the stop's place in the leg; it only makes the
  # check complete here.
  defp stop_form(id, i, attrs, action) do
    %Stop{}
    |> Trips.change_stop(Map.put(attrs, "kind", "rest"))
    |> Map.put(:action, action)
    |> to_form(as: "stops[#{i}]", id: "#{id}-stop-#{i}")
  end

  defp leg_form(id, attrs, action) do
    %Leg{}
    |> Trips.change_leg(attrs)
    |> Map.put(:action, action)
    |> to_form(as: :leg, id: "#{id}-leg")
  end

  defp leg_name([point]), do: point.name

  defp leg_name(points),
    do: String.slice("#{hd(points).name} → #{List.last(points).name}", 0, 120)

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="max-w-2xl space-y-2">
      <form :if={!@rows} id={"#{@id}-paste"} phx-submit="read" phx-target={@myself} class="space-y-2">
        <.input
          id={"#{@id}-link"}
          name="link"
          type="url"
          value={@link}
          label={gettext("Google Maps link")}
          placeholder="https://maps.app.goo.gl/…"
          autocomplete="off"
          required
        />
        <p class="text-xs text-base-content/70">
          {gettext(
            "From Share in Google Maps: directions or a place. Its stops are shown for you to check before anything is saved."
          )}
        </p>
        <p :if={@status == :reading} id={"#{@id}-reading"} role="status" class="text-sm">
          {gettext("Reading the link and looking up its places…")}
        </p>
        <.error :if={match?({:error, _}, @status)} id={"#{@id}-error"} role="alert">
          {error_text(@status)}
        </.error>
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm" phx-disable-with={gettext("Reading…")}>
            {gettext("Read the link")}
          </button>
          <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">
            {gettext("Cancel")}
          </button>
        </div>
      </form>

      <.form
        :if={@rows}
        for={@leg_form}
        id={"#{@id}-preview"}
        phx-submit="save"
        phx-target={@myself}
        class="space-y-2"
      >
        <.input field={@leg_form[:name]} label={gettext("Leg name")} required />
        <p class="text-sm">
          {gettext("Check each stop: its name and where it is. Nothing is saved until you save.")}
        </p>
        <ol id={"#{@id}-stops"} class="space-y-3 border-l ps-4">
          <li :for={row <- @rows} id={"#{@id}-row-#{row.index}"} class="space-y-1">
            <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
              <.input
                field={row.form[:name]}
                label={gettext("Stop %{n}: name", n: row.index + 1)}
              />
              <.input
                field={row.form[:coordinates]}
                label={gettext("Coordinates (lat, lon)")}
                placeholder="-12.5, -45.25"
              />
            </div>
            <p
              :if={row.form[:coordinates].value in [nil, ""] && !row.skip}
              id={"#{@id}-unplaced-#{row.index}"}
              role="alert"
              class="text-sm"
            >
              <.status level={:yellow}>
                {gettext("Not found on the map: type its coordinates or leave it out.")}
              </.status>
            </p>
            <p :if={row.found} id={"#{@id}-found-#{row.index}"} class="text-xs text-base-content/70">
              {gettext("Address search found: %{place}. Check it is the right place.",
                place: row.found
              )}
            </p>
            <.input
              id={"#{@id}-skip-#{row.index}"}
              name={"stops[#{row.index}][skip]"}
              type="checkbox"
              checked={row.skip}
              label={gettext("Leave this stop out")}
            />
          </li>
        </ol>
        <.error :if={@status == {:error, :none_kept}} id={"#{@id}-error"} role="alert">
          {error_text(@status)}
        </.error>
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm">{gettext("Save leg")}</button>
          <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">
            {gettext("Cancel")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  defp error_text({:error, :not_google}),
    do:
      gettext(
        "Only Google Maps links are accepted: maps.app.goo.gl/… from Share, or google.com/maps/…"
      )

  defp error_text({:error, :off_google}),
    do: gettext("This link leads away from Google Maps, so it was not followed.")

  defp error_text({:error, :unreadable}),
    do: gettext("Could not read this link. Add the leg's stops by hand.")

  defp error_text({:error, :unavailable}),
    do: gettext("Google Maps could not be reached to open this link. Try again in a moment.")

  defp error_text({:error, :none_kept}),
    do: gettext("Keep at least one stop, or cancel.")
end
