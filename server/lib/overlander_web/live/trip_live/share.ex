defmodule OverlanderWeb.TripLive.Share do
  @moduledoc """
  A Google Maps link shared from the phone (#105). The iPhone's share sheet
  cannot list a web app, so an Apple Shortcut there opens
  `/trips/share?url=<link>` (README, "Share from the iPhone"); the Shortcut
  holds no secret, the owner's own browser session does the rest. Signed
  out, `UserAuth.store_return_to/2` brings the owner back here after the
  passkey.

  The owner picks the trip (the one "Today" is about first) and the day; the
  link's stops are read, checked and saved as a leg on that day by
  `MapsLinkForm`, as from the trip editor (#104), and the owner lands on the
  trip. The link is a trust boundary: text of at most 2,400 bytes once
  URL-encoded, then `Overlander.Trips.MapsLink`'s own checks; it is read only
  once this page is connected for the owner.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Trips
  alias OverlanderWeb.TripLive.{Labels, MapsLinkForm}

  # Measured URL-encoded, the most a Shortcut can make of it, so that every
  # link taken here also fits what `UserAuth.store_return_to/2` keeps across
  # the sign-in (2,500 bytes with "/trips/share?url="). A share sheet's Maps
  # link is far shorter.
  @max_encoded_url_bytes 2_400

  @impl true
  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope
    trips = Trips.list_trips(scope)
    trip = default_trip(scope, trips)

    {link, refused} =
      case params["url"] do
        nil ->
          {"", false}

        url when is_binary(url) ->
          if byte_size(URI.encode_www_form(url)) <= @max_encoded_url_bytes,
            do: {url, false},
            else: {"", true}

        _not_text ->
          {"", true}
      end

    {:ok,
     socket
     |> assign(page_title: gettext("Shared link"), trips: trips, link: link, refused: refused)
     |> pick(trip, trip && List.first(trip.days))}
  end

  @impl true
  def handle_event("pick", %{"pick" => picked}, %{assigns: %{trip: %{} = trip}} = socket)
      when is_map(picked) do
    # Only a trip on the list, and a day of the trip picked: its first when
    # the trip changes.
    case Enum.find(socket.assigns.trips, &(to_string(&1.id) == picked["trip_id"])) do
      %{id: id} when id != trip.id ->
        other = Trips.get_trip(socket.assigns.current_scope, id)
        {:noreply, pick(socket, other, other && List.first(other.days))}

      _same ->
        day = Enum.find(trip.days, &(to_string(&1.id) == picked["day_id"]))
        {:noreply, pick(socket, trip, day)}
    end
  end

  def handle_event("pick", _params, socket), do: {:noreply, socket}

  def handle_event("cancel", _params, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/trips")}

  @impl true
  def handle_info({MapsLinkForm, :saved}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Leg added from the Google Maps link."))
     |> push_navigate(to: ~p"/trips/#{socket.assigns.trip.id}")}
  end

  # None was chosen, or the day (or its trip) was removed meanwhile: the
  # stops stay on show, the owner's choice where it is still there.
  def handle_info({MapsLinkForm, :gone}, socket) do
    %{current_scope: scope, trip: trip, day: day} = socket.assigns
    trips = Trips.list_trips(scope)
    trip = Trips.get_trip(scope, trip.id) || default_trip(scope, trips)
    day = day && trip && Enum.find(trip.days, &(&1.id == day.id))

    {:noreply,
     socket
     |> put_flash(:error, gettext("Choose a day of the trip to save the leg to."))
     |> assign(trips: trips)
     |> pick(trip, day)}
  end

  # The trip "Today" is about, else the newest.
  defp default_trip(scope, trips) do
    cond do
      trip = Trips.current_trip(scope) -> trip
      trips != [] -> Trips.get_trip(scope, hd(trips).id)
      true -> nil
    end
  end

  defp pick(socket, trip, day) do
    form =
      to_form(%{"trip_id" => trip && trip.id, "day_id" => day && day.id}, as: :pick)

    assign(socket, trip: trip, day: day, pick_form: form)
  end

  defp day_label(trip, day),
    do:
      Enum.join(
        Enum.reject([Labels.day_heading(trip, day.position), day.title], &is_nil/1),
        " · "
      )

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div id="share" class="space-y-4">
        <.header>
          {gettext("Add a shared Google Maps link")}
          <:subtitle>{gettext("Choose the trip and the day, check the stops, then save.")}</:subtitle>
        </.header>

        <.error :if={@refused} id="share-error" role="alert">
          {gettext("This shared link is too long or is not text, so it was not read. Paste it below.")}
        </.error>

        <p :if={!@trip} id="share-no-trip">
          {gettext("There is no trip to add it to yet.")}
          <.link navigate={~p"/trips"} class="link">{gettext("Create a trip")}</.link>
        </p>

        <div :if={@trip} class="max-w-2xl space-y-4">
          <.form for={@pick_form} id="share-pick" phx-change="pick" class="grid sm:grid-cols-2 gap-2">
            <.input
              field={@pick_form[:trip_id]}
              type="select"
              label={gettext("Trip")}
              options={Enum.map(@trips, &{&1.name, &1.id})}
            />
            <.input
              field={@pick_form[:day_id]}
              type="select"
              label={gettext("Day")}
              prompt={gettext("Choose a day")}
              options={Enum.map(@trip.days, &{day_label(@trip, &1), &1.id})}
            />
          </.form>
          <p :if={@trip.days == []} id="share-no-day" class="text-sm">
            <.status level={:yellow}>
              {gettext("This trip has no days yet: add one in the trip first.")}
            </.status>
            <.link navigate={~p"/trips/#{@trip.id}"} class="link">{gettext("Open the trip")}</.link>
          </p>

          <.live_component
            module={MapsLinkForm}
            id="share-link"
            trip={@trip}
            day={@day}
            link={@link}
            current_scope={@current_scope}
          />
        </div>
      </div>
    </Layouts.app>
    """
  end
end
