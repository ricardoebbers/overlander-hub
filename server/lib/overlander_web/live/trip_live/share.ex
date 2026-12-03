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
  trip. The link is a trust boundary: text of at most 2,000 bytes, then
  `Overlander.Trips.MapsLink`'s own checks; it is read only once this page is
  connected for the owner.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Trips
  alias OverlanderWeb.TripLive.{Labels, MapsLinkForm}

  # Longer than a Maps link from a share sheet; what the session cookie keeps
  # across the sign-in (`UserAuth.store_return_to/2`) once URL-encoded.
  @max_url_bytes 2_000

  @impl true
  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope
    trips = Trips.list_trips(scope)
    current = Trips.current_trip(scope)

    trip =
      cond do
        current -> current
        trips != [] -> Trips.get_trip(scope, hd(trips).id)
        true -> nil
      end

    {link, refused} =
      case params["url"] do
        nil -> {"", false}
        url when is_binary(url) and byte_size(url) <= @max_url_bytes -> {url, false}
        _too_long_or_not_text -> {"", true}
      end

    {:ok,
     socket
     |> assign(page_title: gettext("Shared link"), trips: trips, link: link, refused: refused)
     |> pick(trip, trip && List.first(trip.days))}
  end

  @impl true
  def handle_event("pick", %{"pick" => picked}, %{assigns: %{trip: %{} = trip}} = socket)
      when is_map(picked) do
    # Only a trip on the list, and the days of the trip picked.
    trip =
      case Enum.find(socket.assigns.trips, &(to_string(&1.id) == picked["trip_id"])) do
        %{id: id} when id != trip.id -> Trips.get_trip(socket.assigns.current_scope, id) || trip
        _ -> trip
      end

    day = Enum.find(trip.days, &(to_string(&1.id) == picked["day_id"])) || List.first(trip.days)
    {:noreply, pick(socket, trip, day)}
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

  # The day was removed meanwhile, or none was chosen: the stops stay on show.
  def handle_info({MapsLinkForm, :gone}, socket) do
    trip = Trips.get_trip(socket.assigns.current_scope, socket.assigns.trip.id)

    {:noreply,
     socket
     |> put_flash(:error, gettext("Choose a day of the trip to save the leg to."))
     |> then(&if(trip, do: pick(&1, trip, List.first(trip.days)), else: &1))}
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
