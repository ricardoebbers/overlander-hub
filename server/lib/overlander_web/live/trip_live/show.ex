defmodule OverlanderWeb.TripLive.Show do
  @moduledoc """
  Owner's editor for one trip: departure and state, then days → legs → stops,
  each day's border mark, time zones, driving hours (with the sun at its
  first and last stop, `Overlander.Trips.Daylight`) and lodging, the document kinds each
  border day requires (with what the trip's documents lack for it, per
  traveller once the trip lists them), and the trip's contacts, travellers and
  documents. On a trip in progress the contacts of a chosen type come nearest
  first (`Trips.nearest_help/3`). Each leg and each driving day shows its road
  distance and driving time, a day flagged when they do not fit its driving
  hours, and the trip its totals (`Trips.road_figures/1`); they follow the
  roads `RouteLeg` finds without a reload (once no form but a stop's is open),
  and a leg says while its road is being looked up, and when it was not found
  or the road service could not be reached, with a way to ask again (#205). A
  day takes stops before it has a leg (`Trips.add_day_stop/3`), and the stop
  form stays open for the next stop. Order changes
  with ↑/↓ buttons (phones, keyboards, screen readers) or by dragging on a
  desktop (the `Sortable` hook). Above the days, the whole trip on one map
  (`TripMap`); a day picked on it, by its card's button or in the map's list
  is zoomed to, as is a part of the trip between border days, and the owner
  turns layers of stored places on and colours the route (#123). Stop
  and lodging forms come with a map (the leg's or the day's route on it, along
  the road once it is known) and an address search (`StopPicker`), which also
  fill in a new stop's name from the place. A day's
  leg can also come from a Google Maps share link (`MapsLinkForm`). Each day
  lists the roads it uses (#122), its worst state as a status and each road
  whose information is older than the trip's limit marked "check again"; the
  day before such a day, the page says so above the days. After the days,
  their split from the places where the car could stop for the night
  (`SplitPlanner`, #119), the places compared for each day's stay
  (`StayCandidates`, #120), the border waits and their holiday calendar
  (`BorderWaits`, #121; each border day shows its own expected wait), then
  the trip's "before departure" list (`Checklist`, #116).
  Printing the page gives the itinerary (`Itinerary`) instead.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Trips

  alias Overlander.Trips.{
    BorderWait,
    ChecklistItem,
    Contact,
    Day,
    Daylight,
    Document,
    Leg,
    Lodging,
    Requirement,
    Road,
    RouteLeg,
    Stop,
    Traveller,
    Trip
  }

  alias OverlanderWeb.TripLive.{
    BorderWaits,
    Checklist,
    Itinerary,
    Labels,
    MapsLinkForm,
    SplitPlanner,
    StayCandidates,
    StopPicker,
    TripMap
  }

  @types %{
    "day" => :day,
    "leg" => :leg,
    "stop" => :stop,
    "lodging" => :lodging,
    "contact" => :contact,
    "document" => :document,
    "requirement" => :requirement,
    "traveller" => :traveller,
    "road" => :road
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {trip_id, ""} ->
        # Before reading the trip, so a road stored in between is not missed.
        # Nothing comes through for someone who may not see it: they leave.
        if connected?(socket), do: RouteLeg.subscribe(trip_id)
        Trips.get_trip(socket.assigns.current_scope, trip_id)

      _ ->
        nil
    end
    |> case do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Trip not found."))
         |> push_navigate(to: ~p"/trips")}

      trip ->
        {:ok,
         socket
         |> assign_help_category(nil)
         |> assign(map_view: nil, map_colour: "day", map_layers: [])
         |> assign_trip(trip)
         |> assign(trip_form: nil, editing: nil, edit_form: nil, adding: nil, add_form: nil)
         |> assign(stop_added: nil)
         |> assign(checklist_editing: nil, checklist_form: nil, hide_done: false)
         |> next_checklist_day()}
    end
  end

  # A leg's road (and its figures) arrived, or could not be asked for. An open
  # form is left alone, so nothing typed in it is lost and its map stays the
  # one drawn; closing it reloads. A new stop's form keeps what is typed in it
  # (`change_add`) and its map redraws, so the road shows while it stays open.
  @impl true
  def handle_info(
        {:routed, _leg_id},
        %{assigns: %{editing: nil, adding: adding, trip_form: nil}} = socket
      )
      when adding == nil or elem(adding, 0) in [:stop, :day_stop],
      do: {:noreply, reload(socket)}

  # A stretch between overnight places (#119) shows only in `SplitPlanner`,
  # which keeps its own forms: its places follow at once, open forms or not.
  def handle_info({:routed, {:place, _id}}, %{assigns: %{trip: trip}} = socket) do
    fresh = Trips.get_trip(socket.assigns.current_scope, trip.id)
    places = if fresh, do: fresh.overnight_places, else: trip.overnight_places
    {:noreply, assign(socket, trip: %{trip | overnight_places: places})}
  end

  def handle_info({:routed, _leg_id}, socket), do: {:noreply, socket}

  # A leg from a Google Maps link was saved (`MapsLinkForm`), or its day is gone.
  def handle_info({MapsLinkForm, :saved}, socket) do
    {:noreply,
     socket
     |> assign(adding: nil, add_form: nil)
     |> put_flash(:info, gettext("Leg added from the Google Maps link."))
     |> reload()}
  end

  def handle_info({MapsLinkForm, :gone}, socket),
    do: {:noreply, socket |> assign(adding: nil, add_form: nil) |> reload()}

  # A new day where the trip starts changes what is overdue or due soon (#116).
  # Only the list is worked out again, so open forms and the map are left alone.
  def handle_info(:checklist_day, %{assigns: %{trip: trip}} = socket) do
    checklist = Trips.checklist(trip)

    {:noreply,
     socket
     |> assign(checklist: checklist, road_reminder: Trips.road_reminder(trip, checklist.today))
     |> next_checklist_day()}
  end

  # A candidate stay changed or was picked (#120): the day's stay may have too,
  # so a stay form left open would write over it and is closed.
  def handle_info({StayCandidates, :changed}, socket) do
    socket =
      case socket.assigns do
        %{editing: {Lodging, _}} -> assign(socket, editing: nil, edit_form: nil)
        %{adding: {:lodging, _}} -> assign(socket, adding: nil, add_form: nil)
        _other -> socket
      end

    {:noreply, reload(socket)}
  end

  # The holiday calendar or its checked date changed (#121).
  def handle_info({BorderWaits, :changed}, socket), do: {:noreply, reload(socket)}

  # The overnight places or the split's limits changed (#119).
  def handle_info({SplitPlanner, :changed}, socket), do: {:noreply, reload(socket)}

  # A split was applied: days, legs and driving hours changed under any form
  # left open, which is closed so it cannot write over them.
  def handle_info({SplitPlanner, :applied, written}, socket) do
    {:noreply,
     socket
     |> assign(editing: nil, edit_form: nil, adding: nil, add_form: nil)
     |> put_flash(
       :info,
       ngettext(
         "%{count} day planned from the proposal.",
         "%{count} days planned from the proposal.",
         written
       )
     )
     |> reload()}
  end

  # ── Trip ───────────────────────────────────────────────────────────────

  @impl true
  def handle_event("edit_trip", _, socket),
    do: {:noreply, assign(socket, trip_form: to_form(Trips.change_trip(socket.assigns.trip)))}

  def handle_event("save_trip", %{"trip" => params}, socket) do
    case Trips.update_trip(socket.assigns.current_scope, socket.assigns.trip, params) do
      {:ok, _} -> {:noreply, socket |> assign(trip_form: nil) |> reload()}
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, trip_form: to_form(cs))}
    end
  end

  def handle_event(action, _, socket) when action in ["start", "finish"] do
    %{current_scope: scope, trip: trip} = socket.assigns

    result =
      if action == "start",
        do: Trips.start_trip(scope, trip),
        else: Trips.finish_trip(scope, trip)

    case result do
      {:ok, _} ->
        {:noreply, reload(socket)}

      {:error, _} ->
        {:noreply,
         socket |> put_flash(:error, gettext("The trip already changed state.")) |> reload()}
    end
  end

  # ── Nearest help ───────────────────────────────────────────────────────

  def handle_event("help_category", %{"help" => %{"category" => category}}, socket) do
    category = if category in Contact.categories(), do: category
    {:noreply, socket |> assign_help_category(category) |> reload()}
  end

  # ── Trip map ───────────────────────────────────────────────────────────

  # The day the map zooms to; none (or one not on it) is the whole trip.
  def handle_event("map_day", params, socket),
    do: {:noreply, assign_map_view(socket, {:day, to_int(params["id"] || "")})}

  # A day or a part of the trip from the "Show on the map" list.
  def handle_event("map_view", %{"map" => %{"view" => view}}, socket),
    do: {:noreply, assign_map_view(socket, view)}

  # How the route is coloured and which layers of places are on (#123).
  def handle_event("map_options", %{"map" => %{"colour" => colour}} = params, socket) do
    {:noreply,
     socket
     |> assign(
       map_colour: TripMap.colour(colour),
       map_layers: TripMap.layer_keys(params["layers"])
     )
     |> assign_map_places()}
  end

  # Anything else a client sends changes nothing on the map.
  def handle_event(event, _params, socket) when event in ~w(map_view map_options),
    do: {:noreply, socket}

  # ── Before departure (#116) ────────────────────────────────────────────

  # Its own form, so it stays open while a road arrives or another form is used.
  def handle_event("checklist_add", _, socket),
    do: {:noreply, open_checklist(socket, %ChecklistItem{})}

  def handle_event("checklist_edit", %{"id" => id}, socket),
    do: with_checklist_item(socket, id, &{:noreply, open_checklist(socket, &1)})

  def handle_event("checklist_change", %{"checklist_item" => params}, socket) do
    case socket.assigns.checklist_editing do
      nil ->
        {:noreply, socket}

      item ->
        form = item |> Trips.change_checklist_item(params) |> Map.put(:action, :validate)
        {:noreply, assign(socket, checklist_form: to_form(form))}
    end
  end

  def handle_event("checklist_save", %{"checklist_item" => params}, socket) do
    %{current_scope: scope, trip: trip, checklist_editing: editing} = socket.assigns

    result =
      case editing do
        %ChecklistItem{id: nil} ->
          Trips.add_checklist_item(scope, trip, params)

        %ChecklistItem{id: id} ->
          # Read again, so a change made elsewhere meanwhile is the base.
          with %ChecklistItem{} = item <- Trips.get_item(trip, :checklist_item, id),
               do: Trips.update_checklist_item(scope, item, params)

        # A late submit after the form closed.
        nil ->
          nil
      end

    case result do
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, checklist_form: to_form(cs))}
      _ -> {:noreply, socket |> assign(checklist_editing: nil, checklist_form: nil) |> reload()}
    end
  end

  def handle_event("checklist_cancel", _, socket),
    do: {:noreply, assign(socket, checklist_editing: nil, checklist_form: nil)}

  def handle_event("checklist_tick", %{"id" => id} = params, socket) do
    with_checklist_item(socket, id, fn item ->
      done = params["done"] == "true"
      {:ok, _} = Trips.tick_checklist_item(socket.assigns.current_scope, item, done)
      {:noreply, reload(socket)}
    end)
  end

  def handle_event("checklist_remove", %{"id" => id}, socket) do
    with_checklist_item(socket, id, fn item ->
      {:ok, _} = Trips.remove_checklist_item(socket.assigns.current_scope, item)
      # Its form goes with it, rather than coming back when it is restored.
      {:noreply, socket |> close_checklist_form(item) |> reload()}
    end)
  end

  def handle_event("checklist_restore", %{"id" => id}, socket) do
    with_checklist_item(socket, id, fn item ->
      {:ok, _} = Trips.restore_checklist_item(socket.assigns.current_scope, item)
      {:noreply, reload(socket)}
    end)
  end

  def handle_event("checklist_hide_done", _, socket),
    do: {:noreply, assign(socket, hide_done: !socket.assigns.hide_done)}

  # ── Adding ─────────────────────────────────────────────────────────────

  def handle_event("add_day", _, socket) do
    {:ok, _} = Trips.add_day(socket.assigns.current_scope, socket.assigns.trip)
    {:noreply, reload(socket)}
  end

  def handle_event("show_add", %{"type" => "leg", "parent" => day_id}, socket) do
    form = to_form(Trips.change_leg(%Leg{}))
    {:noreply, assign(socket, adding: {:leg, to_int(day_id)}, add_form: form, editing: nil)}
  end

  # The form and its state are MapsLinkForm's.
  def handle_event("show_add", %{"type" => "maps_link", "parent" => day_id}, socket),
    do:
      {:noreply,
       assign(socket, adding: {:maps_link, to_int(day_id)}, add_form: nil, editing: nil)}

  def handle_event("show_add", %{"type" => "stop", "parent" => leg_id}, socket),
    do: {:noreply, open_add_stop(socket, {:stop, to_int(leg_id)})}

  # A day without legs takes stops too: the first one brings a leg (#205).
  def handle_event("show_add", %{"type" => "day_stop", "parent" => day_id}, socket),
    do: {:noreply, open_add_stop(socket, {:day_stop, to_int(day_id)})}

  def handle_event("show_add", %{"type" => "lodging", "parent" => day_id}, socket) do
    form = to_form(Trips.change_lodging(%Lodging{}))
    {:noreply, assign(socket, adding: {:lodging, to_int(day_id)}, add_form: form, editing: nil)}
  end

  # Checked today, as the owner usually adds a road right after reading its sources.
  def handle_event("show_add", %{"type" => "road", "parent" => day_id}, socket) do
    road = %Road{state: "no_recent_data", checked_on: socket.assigns.checklist.today}
    form = to_form(Trips.change_road(road))
    {:noreply, assign(socket, adding: {:road, to_int(day_id)}, add_form: form, editing: nil)}
  end

  def handle_event("show_add", %{"type" => "contact"}, socket) do
    form = to_form(Trips.change_contact(%Contact{category: "other"}))

    {:noreply,
     assign(socket, adding: {:contact, socket.assigns.trip.id}, add_form: form, editing: nil)}
  end

  def handle_event("show_add", %{"type" => "requirement", "parent" => day_id}, socket) do
    form = to_form(Trips.change_requirement(%Requirement{}))

    {:noreply,
     assign(socket, adding: {:requirement, to_int(day_id)}, add_form: form, editing: nil)}
  end

  def handle_event("show_add", %{"type" => "traveller"}, socket) do
    form = to_form(Trips.change_traveller(%Traveller{type: "person"}))

    {:noreply,
     assign(socket, adding: {:traveller, socket.assigns.trip.id}, add_form: form, editing: nil)}
  end

  def handle_event("show_add", %{"type" => "document"}, socket) do
    form = to_form(Trips.change_document(%Document{owner: "person"}))

    {:noreply,
     assign(socket, adding: {:document, socket.assigns.trip.id}, add_form: form, editing: nil)}
  end

  # A late submit after the form closed (double click, two tabs) does nothing;
  # nor does one while a Maps link is open (its form is MapsLinkForm's).
  def handle_event("create", _params, %{assigns: %{adding: adding}} = socket)
      when adding == nil or elem(adding, 0) == :maps_link,
      do: {:noreply, socket}

  # The stop form keeps what is typed and placed in it through a re-render
  # (a road arriving meanwhile), since it stays open for the next stop.
  # After a refused submit, its errors follow the fields until they are fixed.
  def handle_event("change_add", %{"stop" => params}, %{assigns: %{adding: {type, _}}} = socket)
      when type in [:stop, :day_stop] do
    changeset = Trips.change_stop(new_stop(), params)
    action = socket.assigns.add_form.source.action
    {:noreply, assign(socket, add_form: to_form(changeset, action: action))}
  end

  def handle_event("change_add", _params, socket), do: {:noreply, socket}

  def handle_event("create", params, socket) do
    case add_child(socket.assigns, params) do
      # Open for the next one, emptied.
      {:ok, %Stop{name: name}} ->
        {:noreply,
         socket
         |> assign(add_form: to_form(Trips.change_stop(new_stop())), stop_added: name)
         |> reload()}

      {:ok, _} ->
        {:noreply, socket |> assign(adding: nil, add_form: nil) |> reload()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, add_form: to_form(cs), stop_added: nil)}

      {:error, _} ->
        {:noreply, socket |> assign(adding: nil) |> reload()}
    end
  end

  # ── Editing, deleting, moving ──────────────────────────────────────────

  # A requirement or a traveller is only added or removed.
  def handle_event("edit", %{"type" => type}, socket) when type in ~w(requirement traveller),
    do: {:noreply, socket}

  def handle_event("edit", %{"type" => type, "id" => id}, socket) do
    with_item(socket, type, id, fn item ->
      {:noreply,
       assign(socket,
         editing: {item.__struct__, item.id},
         edit_form: to_form(change(item)),
         adding: nil
       )}
    end)
  end

  def handle_event("save", _params, %{assigns: %{editing: nil}} = socket), do: {:noreply, socket}

  def handle_event("save", params, socket) do
    {schema, id} = socket.assigns.editing
    type = schema_type(schema)
    key = Atom.to_string(type)

    with_item(socket, key, id, fn item ->
      case Trips.update_item(socket.assigns.current_scope, item, params[key] || %{}) do
        {:ok, _} -> {:noreply, socket |> assign(editing: nil, edit_form: nil) |> reload()}
        {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, edit_form: to_form(cs))}
      end
    end)
  end

  def handle_event("cancel", _, socket),
    do:
      {:noreply,
       socket
       |> assign(editing: nil, edit_form: nil, adding: nil, add_form: nil, trip_form: nil)
       |> reload()}

  def handle_event("delete", %{"type" => type, "id" => id}, socket) do
    with_item(socket, type, id, fn item ->
      {:ok, _} = Trips.delete_item(socket.assigns.current_scope, item)
      {:noreply, reload(socket)}
    end)
  end

  # After the road service could not be reached: ask again now (#205).
  def handle_event("retry_route", %{"id" => id}, socket) do
    with_item(socket, "leg", id, fn leg ->
      :ok = Trips.retry_route(socket.assigns.current_scope, leg)
      {:noreply, reload(socket)}
    end)
  end

  # Lodgings and contacts have no position.
  def handle_event("move", %{"type" => type}, socket) when type not in ~w(day leg stop road),
    do: {:noreply, socket}

  def handle_event("move", %{"type" => type, "id" => id, "position" => position}, socket) do
    with_item(socket, type, id, fn item ->
      :ok = Trips.move_item(socket.assigns.current_scope, item, to_int(position))
      {:noreply, reload(socket)}
    end)
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:leg, day_id}}, params) do
    case Trips.get_item(trip, :day, day_id) do
      nil -> {:error, :not_found}
      day -> Trips.add_leg(scope, day, params["leg"] || %{})
    end
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:stop, leg_id}}, params) do
    case Trips.get_item(trip, :leg, leg_id) do
      nil -> {:error, :not_found}
      leg -> Trips.add_stop(scope, leg, params["stop"] || %{})
    end
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:day_stop, day_id}}, params) do
    case Trips.get_item(trip, :day, day_id) do
      nil -> {:error, :not_found}
      day -> Trips.add_day_stop(scope, day, params["stop"] || %{})
    end
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:lodging, day_id}}, params) do
    case Trips.get_item(trip, :day, day_id) do
      nil -> {:error, :not_found}
      day -> Trips.add_lodging(scope, day, params["lodging"] || %{})
    end
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:road, day_id}}, params) do
    case Trips.get_item(trip, :day, day_id) do
      nil -> {:error, :not_found}
      day -> Trips.add_road(scope, day, params["road"] || %{})
    end
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:contact, _}}, params),
    do: Trips.add_contact(scope, trip, params["contact"] || %{})

  defp add_child(%{current_scope: scope, trip: trip, adding: {:requirement, day_id}}, params) do
    case Trips.get_item(trip, :day, day_id) do
      nil -> {:error, :not_found}
      day -> Trips.add_requirement(scope, day, params["requirement"] || %{})
    end
  end

  defp add_child(%{current_scope: scope, trip: trip, adding: {:traveller, _}}, params),
    do: Trips.add_traveller(scope, trip, params["traveller"] || %{})

  defp add_child(%{current_scope: scope, trip: trip, adding: {:document, _}}, params),
    do: Trips.add_document(scope, trip, params["document"] || %{})

  defp open_add_stop(socket, adding) do
    form = to_form(Trips.change_stop(new_stop()))
    assign(socket, adding: adding, add_form: form, editing: nil, stop_added: nil)
  end

  defp new_stop, do: %Stop{kind: "rest"}

  defp open_checklist(socket, %ChecklistItem{} = item) do
    assign(socket,
      checklist_editing: item,
      checklist_form: to_form(Trips.change_checklist_item(item))
    )
  end

  defp close_checklist_form(socket, %ChecklistItem{id: id}) do
    case socket.assigns.checklist_editing do
      %ChecklistItem{id: ^id} -> assign(socket, checklist_editing: nil, checklist_form: nil)
      _other -> socket
    end
  end

  defp next_checklist_day(%{assigns: %{trip: trip}} = socket) do
    if connected?(socket) do
      today = trip.time_zone |> DateTime.now!() |> DateTime.to_date()
      midnight = Trip.instant(Date.add(today, 1), ~T[00:00:00], trip.time_zone)
      wait = DateTime.diff(midnight, DateTime.utc_now(), :millisecond) + 1000
      Process.send_after(self(), :checklist_day, wait)
    end

    socket
  end

  defp with_checklist_item(socket, id, fun) do
    case Trips.get_item(socket.assigns.trip, :checklist_item, to_int(id)) do
      nil -> {:noreply, reload(socket)}
      item -> fun.(item)
    end
  end

  defp with_item(socket, type, id, fun) do
    case Map.fetch(@types, type) do
      {:ok, kind} ->
        case Trips.get_item(socket.assigns.trip, kind, to_int(id)) do
          nil -> {:noreply, reload(socket)}
          item -> fun.(item)
        end

      :error ->
        {:noreply, socket}
    end
  end

  defp change(%Day{} = day), do: Trips.change_day(day)
  defp change(%Leg{} = leg), do: Trips.change_leg(leg)
  defp change(%Stop{} = stop), do: Trips.change_stop(stop)
  defp change(%Lodging{} = lodging), do: Trips.change_lodging(lodging)
  defp change(%Contact{} = contact), do: Trips.change_contact(contact)
  defp change(%Document{} = document), do: Trips.change_document(document)
  defp change(%Road{} = road), do: Trips.change_road(road)

  defp schema_type(Day), do: :day
  defp schema_type(Leg), do: :leg
  defp schema_type(Stop), do: :stop
  defp schema_type(Lodging), do: :lodging
  defp schema_type(Contact), do: :contact
  defp schema_type(Document), do: :document
  defp schema_type(Road), do: :road

  defp reload(socket),
    do: assign_trip(socket, Trips.get_trip(socket.assigns.current_scope, socket.assigns.trip.id))

  defp assign_help_category(socket, category) do
    assign(socket,
      help_category: category,
      help_form: to_form(%{"category" => category || ""}, as: :help)
    )
  end

  defp assign_trip(socket, trip) do
    now = DateTime.utc_now()
    checklist = Trips.checklist(trip, now)

    help =
      if trip.state == "in_progress",
        do: Trips.nearest_help(trip, socket.assigns.help_category, now)

    assign(socket,
      trip: trip,
      help: help,
      help_from: help && Labels.help_from(help.from, now),
      contact_rows: if(help, do: help.contacts, else: Enum.map(trip.contacts, &{&1, nil})),
      page_title: trip.name,
      # Only when it changes is the map's data sent again.
      trip_map: TripMap.data(trip),
      overlaps: Trips.overlapping_stays(trip),
      road: Trips.road_figures(trip),
      gaps: Trips.uncovered_requirements(trip),
      checklist: checklist,
      road_reminder: Trips.road_reminder(trip, checklist.today),
      daylight: Map.new(trip.days, &{&1.id, Daylight.day(trip, &1)}),
      waits: BorderWait.days(trip),
      # Suggestions for both kind fields, so a requirement and a document
      # are typed the same way.
      document_kinds:
        Enum.uniq(
          Enum.map(trip.documents, & &1.kind) ++
            for(day <- trip.days, r <- day.requirements, do: r.document_kind)
        )
    )
    |> assign_map_view(socket.assigns.map_view)
    |> assign_map_places()
  end

  # What the map shows, if it still can (an edit may have taken it off).
  defp assign_map_view(%{assigns: %{trip: trip}} = socket, view),
    do: assign(socket, map_view: TripMap.view(trip, view))

  defp assign_map_places(%{assigns: %{trip: trip, map_layers: layers}} = socket),
    do: assign(socket, map_places: TripMap.places(trip, layers))

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> 0
    end
  end

  # Anything else a client sends (a list, a map, a float) is no id.
  defp to_int(_value), do: 0

  defp editing?(editing, %{__struct__: schema, id: id}), do: editing == {schema, id}

  # A place's search and map beside its form on a laptop, above it on a phone.
  defp picker_grid, do: "grid gap-4 lg:grid-cols-2 lg:items-start"

  # Items stop being draggable while any form is open, so selecting text in an
  # input never starts dragging the day or leg around it.

  # ── Rendering ──────────────────────────────────────────────────────────

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} wide>
      <.link navigate={~p"/trips"} class="link inline-flex min-h-11 items-center text-sm print:hidden">
        ← {gettext("Trips")}
      </.link>

      <div id="trip-header" class="space-y-4 print:hidden">
        <.header>
          {@trip.name}
          <:subtitle>{Labels.departure(@trip)}</:subtitle>
          <:actions>
            <span id="trip-state" data-state={@trip.state}>
              <.status level={Labels.state_level(@trip.state)}>{Labels.state(@trip.state)}</.status>
            </span>
          </:actions>
        </.header>
        <p :if={@trip.days != []} id="trip-totals">
          {Labels.totals(@trip, @road)}
        </p>
        <p :if={@road_reminder} id="road-reminder" role="alert">
          <a href={"#day-#{elem(@road_reminder, 0).id}"} class="inline-flex min-h-11 items-center">
            <.status level={:yellow}>{Labels.road_reminder(@trip, @road_reminder)}</.status>
          </a>
        </p>
        <div class="flex flex-wrap gap-2">
          <button :if={!@trip_form} id="edit-trip" phx-click="edit_trip" class="btn btn-sm">{gettext(
            "Edit trip"
          )}</button>
          <.link id="export-trip" href={~p"/trips/#{@trip.id}/export"} class="btn btn-sm">
            {gettext("Export (JSON)")}
          </.link>
          <.link id="trip-history" navigate={~p"/trips/#{@trip.id}/history"} class="btn btn-sm">
            {gettext("History")}
          </.link>
          <button
            :if={@trip.state == "planned"}
            id="start-trip"
            phx-click="start"
            data-confirm={gettext("Start the trip now? Road alerts become active.")}
            class="btn btn-sm"
          >
            {gettext("Start trip")}
          </button>
          <button
            :if={@trip.state == "in_progress"}
            id="finish-trip"
            phx-click="finish"
            data-confirm={gettext("Finish the trip?")}
            class="btn btn-sm"
          >
            {gettext("Finish trip")}
          </button>
        </div>
      </div>

      <.form
        :if={@trip_form}
        for={@trip_form}
        id="trip-form"
        phx-submit="save_trip"
        class="max-w-2xl rounded-box border p-4 space-y-2 print:hidden"
      >
        <.input field={@trip_form[:name]} label={gettext("Name")} required />
        <%!-- Read before the date it is about; a hint on one field of the row would push it down. --%>
        <p id="trip-form-date-hint" class="pt-2 text-sm text-muted">
          {gettext("Changing the departure date recalculates the date of every day.")}
        </p>
        <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
          <.input
            field={@trip_form[:departure_date]}
            type="date"
            label={gettext("Departure date")}
            aria-describedby="trip-form-date-hint"
          />
          <.input field={@trip_form[:departure_time]} type="time" label={gettext("Departure time")} />
          <.input
            field={@trip_form[:time_zone]}
            type="time_zone"
            label={gettext("Time zone at the origin")}
          />
        </div>
        <.input
          field={@trip_form[:road_check_days]}
          type="number"
          min="1"
          max="365"
          label={gettext("Check a road's information again after (days)")}
          required
        />
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
          <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">{gettext("Cancel")}</button>
        </div>
      </.form>

      <TripMap.trip_map
        :if={@trip.days != []}
        trip={@trip}
        data={@trip_map}
        view={@map_view}
        places={@map_places}
        shown={@map_layers}
        colour={@map_colour}
      />

      <%!-- Days are told apart by a rule between them, legs and stops by
        indentation and a side rule: no frame inside a frame. --%>
      <ol id="days" phx-hook="Sortable" data-type="day" class="divide-y print:hidden">
        <li
          :for={day <- @trip.days}
          id={"day-#{day.id}"}
          data-sortable-item
          data-id={day.id}
          draggable={to_string(@editing == nil and @adding == nil)}
          class="py-4 space-y-2"
        >
          <div class="flex flex-wrap items-center gap-2">
            <h2 class="text-lg font-semibold flex-1">
              {Labels.day_heading(@trip, day.position)}<span :if={day.title}> · {day.title}</span>
            </h2>
            <.tag :if={day.is_border_day} id={"border-day-#{day.id}"} icon="hero-flag-mini">
              {gettext("Border day")}
            </.tag>
            <span :if={day.roads != []} id={"day-roads-state-#{day.id}"}>
              <.status level={Labels.road_level(Road.worst(day.roads))}>
                {Labels.day_roads(Road.worst(day.roads))}
              </.status>
            </span>
            <.tag
              :if={Labels.day_zone(@trip, day)}
              id={"day-zone-#{day.id}"}
              icon="hero-globe-alt-mini"
            >
              {Labels.day_zone(@trip, day)}
            </.tag>
            <button
              :if={TripMap.on_map?(@trip, day)}
              id={"show-on-map-#{day.id}"}
              phx-click={
                JS.push("map_day", value: %{id: day.id})
                |> JS.dispatch("trip-map:show", to: "#trip-map-canvas", detail: %{id: day.id})
              }
              aria-pressed={to_string(@map_view == {:day, day.id})}
              aria-label={gettext("Show day %{n} on the map", n: day.position)}
              class="btn btn-ghost btn-sm"
            >
              {gettext("On the map")}
            </button>
            <.item_actions type="day" item={day} count={length(@trip.days)} />
          </div>
          <.form
            :if={editing?(@editing, day)}
            for={@edit_form}
            id={"edit-day-#{day.id}"}
            phx-submit="save"
            class="max-w-2xl space-y-2"
          >
            <.input field={@edit_form[:title]} label={gettext("Day title")} />
            <.input
              field={@edit_form[:is_border_day]}
              type="checkbox"
              label={gettext("Border day (crosses into another country)")}
            />
            <fieldset class="grid grid-cols-1 sm:grid-cols-2 gap-2">
              <legend class="max-w-prose">
                {gettext(
                  "On a border day: the countries it leaves and enters, whose holidays count for its expected wait."
                )}
              </legend>
              <.input
                field={@edit_form[:leaving_country]}
                label={gettext("Country left")}
                list="holiday-countries"
              />
              <.input
                field={@edit_form[:entering_country]}
                label={gettext("Country entered")}
                list="holiday-countries"
              />
            </fieldset>
            <fieldset class="grid grid-cols-1 sm:grid-cols-2 gap-2">
              <legend class="max-w-prose">
                {gettext(
                  "Choose where the day ends only when it crosses into another time zone: driving ends and check-in are in that one."
                )}
              </legend>
              <.input
                field={@edit_form[:time_zone]}
                type="time_zone"
                label={gettext("Time zone")}
                prompt={gettext("The trip's: %{zone}", zone: @trip.time_zone)}
              />
              <.input
                field={@edit_form[:end_time_zone]}
                type="time_zone"
                label={gettext("Time zone where the day ends")}
                prompt={gettext("Where the day starts")}
              />
            </fieldset>
            <%!-- Only a day with legs is a driving day (Trips.mode_at/1). --%>
            <fieldset :if={day.legs != []} class="grid grid-cols-1 sm:grid-cols-2 gap-2">
              <legend class="max-w-prose">
                {gettext(
                  "Driving hours: outside them, alerts treat the car as parked. Blank means all day."
                )}
              </legend>
              <.input
                field={@edit_form[:drive_start]}
                type="time"
                label={gettext("Driving starts")}
              />
              <.input field={@edit_form[:drive_end]} type="time" label={gettext("Driving ends")} />
            </fieldset>
            <.input field={@edit_form[:notes]} type="textarea" label={gettext("Notes")} />
            <.form_buttons />
          </.form>
          <p
            :if={Labels.driving(@trip, day) && !editing?(@editing, day)}
            id={"driving-#{day.id}"}
            class="max-w-prose"
          >
            {Labels.driving(@trip, day)}
          </p>
          <%!-- Only a day with legs drives (Trips.mode_at/1) and has hours in its form. --%>
          <p
            :if={day.legs != [] && Day.ends_before_start?(day, @trip) && !editing?(@editing, day)}
            id={"driving-reversed-#{day.id}"}
            role="alert"
          >
            <.status level={:red}>
              {gettext(
                "Driving ends before it starts on this day, so alerts treat the car as parked all day. Change its driving hours."
              )}
            </.status>
          </p>
          <.daylight
            :if={@daylight[day.id] && !editing?(@editing, day)}
            id={"daylight-#{day.id}"}
            trip={@trip}
            day={day}
            daylight={@daylight[day.id]}
          />
          <p :if={@road.days[day.id]} id={"day-road-#{day.id}"}>
            {Labels.day_drive(@road.days[day.id])}
          </p>
          <p
            :if={@road.days[day.id] && @road.days[day.id].short}
            id={"day-short-#{day.id}"}
            role="alert"
          >
            <.status level={:yellow}>{Labels.shortfall(@road.days[day.id])}</.status>
          </p>
          <p
            :if={day.notes && !editing?(@editing, day)}
            class="max-w-prose whitespace-pre-line"
          >
            {day.notes}
          </p>

          <div
            :if={day.is_border_day}
            id={"requirements-#{day.id}"}
            class="rounded-box bg-base-200 p-4 space-y-2"
          >
            <div class="flex flex-wrap items-center gap-2">
              <.tag icon="hero-document-text-mini">{gettext("Required documents")}</.tag>
              <span :if={day.requirements == []} class="text-muted">
                {gettext("none yet")}
              </span>
              <span
                :for={requirement <- day.requirements}
                id={"requirement-#{requirement.id}"}
                class="inline-flex items-center"
              >
                {requirement.document_kind}
                <button
                  phx-click="delete"
                  phx-value-type="requirement"
                  phx-value-id={requirement.id}
                  data-confirm={gettext("Remove %{kind}?", kind: requirement.document_kind)}
                  aria-label={gettext("Remove %{kind}", kind: requirement.document_kind)}
                  class="btn btn-ghost btn-sm btn-square"
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </span>
            </div>
            <ul
              :if={@gaps[day.id]}
              id={"requirement-gaps-#{day.id}"}
              role="alert"
              class="space-y-1"
            >
              <li :for={gap <- @gaps[day.id]}>
                <.status level={:yellow}>{Labels.gap(gap)}</.status>
              </li>
            </ul>
            <.form
              :if={@adding == {:requirement, day.id}}
              for={@add_form}
              id={"add-requirement-#{day.id}"}
              phx-submit="create"
              class="max-w-2xl space-y-2"
            >
              <.input
                field={@add_form[:document_kind]}
                label={gettext("Document kind")}
                list="document-kinds"
                required
              />
              <.form_buttons />
            </.form>
            <button
              :if={@adding != {:requirement, day.id}}
              id={"show-add-requirement-#{day.id}"}
              phx-click="show_add"
              phx-value-type="requirement"
              phx-value-parent={day.id}
              class="btn btn-ghost btn-sm"
            >
              + {gettext("Required document")}
            </button>
          </div>

          <BorderWaits.day_wait
            :if={day.is_border_day}
            trip={@trip}
            day={day}
            wait={@waits[day.id]}
          />

          <div
            :if={day.lodging}
            id={"lodging-#{day.lodging.id}"}
            class="rounded-box bg-base-200 p-4 space-y-2"
          >
            <div class="flex flex-wrap items-center gap-2">
              <.tag icon="hero-home-mini">{gettext("Lodging")}</.tag>
              <span class="font-medium flex-1">{day.lodging.name}</span>
              <a
                href={Labels.map_url(day.lodging)}
                target="_blank"
                rel="noopener"
                class="btn btn-ghost btn-sm"
              >{gettext("map")}</a>
              <.item_actions type="lodging" item={day.lodging} movable={false} />
            </div>
            <p>{Labels.stay(@trip, day.position, day.lodging)}</p>
            <p
              :if={day.lodging.address || day.lodging.phone || day.lodging.booking_url}
              class="flex flex-wrap items-center gap-x-3"
            >
              <span :if={day.lodging.address}>{day.lodging.address}</span>
              <a
                :if={day.lodging.phone}
                href={Labels.tel_url(day.lodging.phone)}
                class="link inline-flex min-h-11 items-center"
              >
                {day.lodging.phone}
              </a>
              <a
                :if={day.lodging.booking_url}
                href={day.lodging.booking_url}
                target="_blank"
                rel="noopener noreferrer"
                class="link inline-flex min-h-11 items-center"
              >
                {gettext("booking")}
              </a>
            </p>
            <p :if={day.lodging.pet_policy}>{gettext("Pets")}: {day.lodging.pet_policy}</p>
            <p :if={day.lodging.parking}>{gettext("Parking")}: {day.lodging.parking}</p>
            <p
              :if={Map.has_key?(@overlaps, day.id)}
              id={"lodging-overlap-#{day.id}"}
              role="alert"
            >
              <.status level={:red}>
                {gettext(
                  "Shares a night with the stay that starts on day %{day}. Change one of them.",
                  day: @overlaps[day.id]
                )}
              </.status>
            </p>
            <div :if={editing?(@editing, day.lodging)} class={picker_grid()}>
              <.live_component
                module={StopPicker}
                id={"picker-edit-lodging-#{day.lodging.id}"}
                form_id={"edit-lodging-#{day.lodging.id}"}
                field={@edit_form[:coordinates]}
                legs={day.legs}
              />
              <.form
                for={@edit_form}
                id={"edit-lodging-#{day.lodging.id}"}
                phx-submit="save"
                class="space-y-2"
              >
                <.lodging_fields form={@edit_form} />
                <.form_buttons />
              </.form>
            </div>
          </div>
          <div :if={@adding == {:lodging, day.id}} class={picker_grid()}>
            <.live_component
              module={StopPicker}
              id={"picker-add-lodging-#{day.id}"}
              form_id={"add-lodging-#{day.id}"}
              field={@add_form[:coordinates]}
              legs={day.legs}
            />
            <.form
              for={@add_form}
              id={"add-lodging-#{day.id}"}
              phx-submit="create"
              class="space-y-2"
            >
              <.lodging_fields form={@add_form} />
              <.form_buttons />
            </.form>
          </div>

          <ol
            id={"legs-#{day.id}"}
            phx-hook="Sortable"
            data-type="leg"
            class="space-y-4 border-l-2 ps-4"
          >
            <li
              :for={leg <- day.legs}
              id={"leg-#{leg.id}"}
              data-sortable-item
              data-id={leg.id}
              draggable={to_string(@editing == nil and @adding == nil)}
              class="space-y-1"
            >
              <div class="flex flex-wrap items-center gap-2">
                <span class="font-medium flex-1">{leg.name}</span>
                <.item_actions type="leg" item={leg} count={length(day.legs)} />
              </div>
              <.leg_road leg={leg} />
              <.directions leg={leg} />
              <.form
                :if={editing?(@editing, leg)}
                for={@edit_form}
                id={"edit-leg-#{leg.id}"}
                phx-submit="save"
                class="max-w-2xl space-y-2"
              >
                <.input field={@edit_form[:name]} label={gettext("Leg name")} required />
                <.input field={@edit_form[:notes]} type="textarea" label={gettext("Notes")} />
                <.form_buttons />
              </.form>

              <ol
                id={"stops-#{leg.id}"}
                phx-hook="Sortable"
                data-type="stop"
                class="border-l ps-4"
              >
                <li
                  :for={stop <- leg.stops}
                  id={"stop-#{stop.id}"}
                  data-sortable-item
                  data-id={stop.id}
                  draggable={to_string(@editing == nil and @adding == nil)}
                  class="py-1"
                >
                  <div class="flex flex-wrap items-center gap-2">
                    <.tag icon="hero-map-pin-mini">{Labels.kind(stop.kind)}</.tag>
                    <span class="flex-1">{stop.name}</span>
                    <a
                      href={Labels.map_url(stop)}
                      target="_blank"
                      rel="noopener"
                      class="btn btn-ghost btn-sm"
                    >{gettext("map")}</a>
                    <.item_actions type="stop" item={stop} count={length(leg.stops)} />
                  </div>
                  <div :if={editing?(@editing, stop)} class={picker_grid()}>
                    <.live_component
                      module={StopPicker}
                      id={"picker-edit-#{stop.id}"}
                      form_id={"edit-stop-#{stop.id}"}
                      field={@edit_form[:coordinates]}
                      legs={[leg]}
                    />
                    <.form
                      for={@edit_form}
                      id={"edit-stop-#{stop.id}"}
                      phx-submit="save"
                      class="space-y-2"
                    >
                      <.stop_fields form={@edit_form} />
                      <.form_buttons />
                    </.form>
                  </div>
                </li>
              </ol>
              <.add_stop
                :if={@adding == {:stop, leg.id}}
                id={"add-stop-#{leg.id}"}
                picker={"picker-add-#{leg.id}"}
                form={@add_form}
                legs={[leg]}
                added={@stop_added}
              />
              <button
                :if={@adding != {:stop, leg.id}}
                id={"show-add-stop-#{leg.id}"}
                phx-click="show_add"
                phx-value-type="stop"
                phx-value-parent={leg.id}
                class="btn btn-ghost btn-sm"
              >
                + {gettext("Stop")}
              </button>
            </li>
          </ol>
          <.add_stop
            :if={@adding == {:day_stop, day.id}}
            id={"add-stop-day-#{day.id}"}
            picker={"picker-add-day-#{day.id}"}
            form={@add_form}
            legs={day.legs}
            added={@stop_added}
          />
          <.form
            :if={@adding == {:leg, day.id}}
            for={@add_form}
            id={"add-leg-#{day.id}"}
            phx-submit="create"
            class="max-w-2xl space-y-2"
          >
            <.input field={@add_form[:name]} label={gettext("Leg name")} required />
            <.form_buttons />
          </.form>

          <div
            :if={day.roads != [] || @adding == {:road, day.id}}
            id={"roads-#{day.id}"}
            class="rounded-box bg-base-200 p-4 space-y-2"
          >
            <.tag>{gettext("Roads")}</.tag>
            <ol
              id={"road-list-#{day.id}"}
              phx-hook="Sortable"
              data-type="road"
              class="divide-y divide-base-300"
            >
              <li
                :for={road <- day.roads}
                id={"road-#{road.id}"}
                data-sortable-item
                data-id={road.id}
                data-state={road.state}
                draggable={to_string(@editing == nil and @adding == nil)}
                class="py-2 space-y-1"
              >
                <div class="flex flex-wrap items-center gap-2">
                  <span class="font-medium flex-1">{road.name}</span>
                  <.status level={Labels.road_level(road.state)}>
                    {Labels.road_state(road.state)}
                  </.status>
                  <.item_actions type="road" item={road} count={length(day.roads)} />
                </div>
                <p :if={Labels.road_facts(road) != ""}>{Labels.road_facts(road)}</p>
                <p :if={road.notes} class="max-w-prose whitespace-pre-line">{road.notes}</p>
                <p class="flex flex-wrap items-center gap-x-3 gap-y-1">
                  <span>{Labels.road_checked(road)}</span>
                  <span
                    :if={Road.check_again?(road, @trip.road_check_days, @checklist.today)}
                    id={"road-check-again-#{road.id}"}
                  >
                    <.status level={:yellow}>{Labels.check_again(@trip, road)}</.status>
                  </span>
                  <a
                    :for={{url, i} <- Enum.with_index(road.sources, 1)}
                    href={url}
                    target="_blank"
                    rel="noopener noreferrer"
                    aria-label={gettext("Source %{n} for %{road}", n: i, road: road.name)}
                    class="link inline-flex min-h-11 items-center"
                  >
                    {URI.parse(url).host}
                  </a>
                </p>
                <.form
                  :if={editing?(@editing, road)}
                  for={@edit_form}
                  id={"edit-road-#{road.id}"}
                  phx-submit="save"
                  class="max-w-2xl space-y-2"
                >
                  <.road_fields form={@edit_form} />
                  <.form_buttons />
                </.form>
              </li>
            </ol>
            <.form
              :if={@adding == {:road, day.id}}
              for={@add_form}
              id={"add-road-#{day.id}"}
              phx-submit="create"
              class="max-w-2xl space-y-2"
            >
              <.road_fields form={@add_form} />
              <.form_buttons />
            </.form>
          </div>
          <.live_component
            :if={@adding == {:maps_link, day.id}}
            module={MapsLinkForm}
            id={"maps-link-#{day.id}"}
            trip={@trip}
            day={day}
            current_scope={@current_scope}
          />
          <div class="flex flex-wrap gap-2">
            <%!-- A day's first stop brings its leg; later ones go on a leg's own button. --%>
            <button
              :if={day.legs == [] && @adding != {:day_stop, day.id}}
              id={"show-add-day-stop-#{day.id}"}
              phx-click="show_add"
              phx-value-type="day_stop"
              phx-value-parent={day.id}
              class="btn btn-sm"
            >
              + {gettext("Stop")}
            </button>
            <button
              :if={@adding != {:leg, day.id}}
              id={"show-add-leg-#{day.id}"}
              phx-click="show_add"
              phx-value-type="leg"
              phx-value-parent={day.id}
              class="btn btn-ghost btn-sm"
            >
              + {gettext("Leg")}
            </button>
            <button
              :if={@adding != {:road, day.id}}
              id={"show-add-road-#{day.id}"}
              phx-click="show_add"
              phx-value-type="road"
              phx-value-parent={day.id}
              class="btn btn-ghost btn-sm"
            >
              + {gettext("Road")}
            </button>
            <button
              :if={@adding != {:maps_link, day.id}}
              id={"show-maps-link-#{day.id}"}
              phx-click="show_add"
              phx-value-type="maps_link"
              phx-value-parent={day.id}
              class="btn btn-ghost btn-sm"
            >
              + {gettext("Leg from a Google Maps link")}
            </button>
            <button
              :if={!day.lodging && @adding != {:lodging, day.id}}
              id={"show-add-lodging-#{day.id}"}
              phx-click="show_add"
              phx-value-type="lodging"
              phx-value-parent={day.id}
              class="btn btn-ghost btn-sm"
            >
              + {gettext("Lodging")}
            </button>
          </div>
        </li>
      </ol>

      <button id="add-day" phx-click="add_day" class="btn print:hidden">+ {gettext("Day")}</button>

      <.live_component module={SplitPlanner} id="day-split" trip={@trip} scope={@current_scope} />

      <.live_component
        module={StayCandidates}
        id="stay-candidates"
        trip={@trip}
        scope={@current_scope}
      />

      <.live_component
        module={BorderWaits}
        id="border-waits"
        trip={@trip}
        scope={@current_scope}
        today={@checklist.today}
      />

      <Checklist.section
        trip={@trip}
        checklist={@checklist}
        form={@checklist_form}
        editing={@checklist_editing}
        hide_done={@hide_done}
      />

      <section id="contacts" class="space-y-4 print:hidden">
        <h2 class="text-xl font-semibold">{gettext("Contacts")}</h2>
        <p :if={@trip.contacts == []} class="text-sm text-muted">
          {gettext("No contacts yet: insurer, vet, consulates, garages.")}
        </p>
        <div
          :if={@help}
          id="nearest-help"
          class="max-w-2xl rounded-box bg-base-200 p-4 space-y-2"
        >
          <.form for={@help_form} id="help-form" phx-change="help_category">
            <.input
              field={@help_form[:category]}
              type="select"
              label={gettext("Nearest help")}
              options={[{gettext("All types"), ""} | Labels.category_options()]}
            />
          </.form>
          <p id="help-from">{@help_from}</p>
          <p :if={@contact_rows == [] && @trip.contacts != []} id="help-none">
            {gettext("No contacts of this type.")}
          </p>
        </div>
        <ul id="contact-list" class="divide-y">
          <li
            :for={{contact, km} <- @contact_rows}
            id={"contact-#{contact.id}"}
            class="py-2 space-y-2"
          >
            <div class="flex flex-wrap items-center gap-2">
              <.tag>{Labels.category(contact.category)}</.tag>
              <span class="font-medium flex-1">{contact.name}</span>
              <span :if={km} id={"contact-distance-#{contact.id}"} class="font-medium">
                {Labels.distance(km)}
              </span>
              <.tag :if={contact.open_24h} id={"contact-24h-#{contact.id}"}>
                {gettext("Open 24 h")}
              </.tag>
              <.item_actions type="contact" item={contact} movable={false} />
            </div>
            <p
              :if={contact.phone || contact.city || contact.country}
              class="flex flex-wrap items-center gap-x-3"
            >
              <a
                :if={contact.phone}
                href={Labels.tel_url(contact.phone)}
                class="link inline-flex min-h-11 items-center"
              >
                {contact.phone}
              </a>
              <span :if={contact.city || contact.country}>
                {Enum.join(Enum.reject([contact.city, contact.country], &is_nil/1), ", ")}
              </span>
            </p>
            <p :if={contact.notes} class="max-w-prose whitespace-pre-line">{contact.notes}</p>
            <div :if={editing?(@editing, contact)} class={picker_grid()}>
              <.live_component
                module={StopPicker}
                id={"picker-edit-contact-#{contact.id}"}
                form_id={"edit-contact-#{contact.id}"}
                field={@edit_form[:coordinates]}
                legs={[]}
              />
              <.form
                for={@edit_form}
                id={"edit-contact-#{contact.id}"}
                phx-submit="save"
                class="space-y-2"
              >
                <.contact_fields form={@edit_form} />
                <.form_buttons />
              </.form>
            </div>
          </li>
        </ul>
        <div :if={match?({:contact, _}, @adding)} class={picker_grid()}>
          <.live_component
            module={StopPicker}
            id="picker-add-contact"
            form_id="add-contact"
            field={@add_form[:coordinates]}
            legs={[]}
          />
          <.form for={@add_form} id="add-contact" phx-submit="create" class="space-y-2">
            <.contact_fields form={@add_form} />
            <.form_buttons />
          </.form>
        </div>
        <button
          :if={!match?({:contact, _}, @adding)}
          id="show-add-contact"
          phx-click="show_add"
          phx-value-type="contact"
          class="btn btn-sm"
        >
          + {gettext("Contact")}
        </button>
      </section>

      <section id="travellers" class="space-y-4 print:hidden">
        <h2 class="text-xl font-semibold">{gettext("Travellers")}</h2>
        <p :if={@trip.travellers == []} class="max-w-prose text-sm text-muted">
          {gettext(
            "No one listed yet, so any document of a kind meets a border day. List the people, the pet and the car to see who lacks one."
          )}
        </p>
        <ul id="traveller-list" class="divide-y">
          <li
            :for={traveller <- @trip.travellers}
            id={"traveller-#{traveller.id}"}
            class="flex flex-wrap items-center gap-2 py-2"
          >
            <.tag>{Labels.document_owner(traveller.type)}</.tag>
            <span class="flex-1 font-medium">{traveller.name}</span>
            <button
              phx-click="delete"
              phx-value-type="traveller"
              phx-value-id={traveller.id}
              data-confirm={gettext("Remove %{name}?", name: traveller.name)}
              aria-label={gettext("Remove %{name}", name: traveller.name)}
              class="btn btn-ghost btn-sm"
            >
              <.icon name="hero-trash" class="size-4" />
              {gettext("Remove")}
            </button>
          </li>
        </ul>
        <.form
          :if={match?({:traveller, _}, @adding)}
          for={@add_form}
          id="add-traveller"
          phx-submit="create"
          class="max-w-2xl space-y-2"
        >
          <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
            <.input
              field={@add_form[:type]}
              type="select"
              label={gettext("Type")}
              options={Labels.document_owner_options()}
            />
            <.input field={@add_form[:name]} label={gettext("Name")} required />
          </div>
          <.form_buttons />
        </.form>
        <button
          :if={!match?({:traveller, _}, @adding)}
          id="show-add-traveller"
          phx-click="show_add"
          phx-value-type="traveller"
          class="btn btn-sm"
        >
          + {gettext("Traveller")}
        </button>
      </section>

      <section id="documents" class="space-y-4 print:hidden">
        <h2 class="text-xl font-semibold">{gettext("Documents")}</h2>
        <p :if={@trip.documents == []} class="text-sm text-muted">
          {gettext("No documents yet: passports, the pet's health papers, the car's papers.")}
        </p>
        <ul id="document-list" class="divide-y">
          <li
            :for={document <- @trip.documents}
            id={"document-#{document.id}"}
            class="py-2 space-y-2"
          >
            <div class="flex flex-wrap items-center gap-2">
              <.tag>{Labels.document_owner(document.owner)}</.tag>
              <span class="font-medium flex-1">
                {document.kind}<span :if={document.owner_name}> · {document.owner_name}</span>
              </span>
              <.item_actions type="document" item={document} movable={false} />
            </div>
            <p
              :if={document.valid_until || document.physical_location}
              class="flex flex-wrap gap-x-3"
            >
              <span :if={document.valid_until}>
                {gettext("valid until %{date}", date: Labels.date(document.valid_until))}
              </span>
              <span :if={document.physical_location}>
                {gettext("paper copy: %{place}", place: document.physical_location)}
              </span>
            </p>
            <.form
              :if={editing?(@editing, document)}
              for={@edit_form}
              id={"edit-document-#{document.id}"}
              phx-submit="save"
              class="max-w-2xl space-y-2"
            >
              <.document_fields form={@edit_form} />
              <.form_buttons />
            </.form>
          </li>
        </ul>
        <.form
          :if={match?({:document, _}, @adding)}
          for={@add_form}
          id="add-document"
          phx-submit="create"
          class="max-w-2xl space-y-2"
        >
          <.document_fields form={@add_form} />
          <.form_buttons />
        </.form>
        <button
          :if={!match?({:document, _}, @adding)}
          id="show-add-document"
          phx-click="show_add"
          phx-value-type="document"
          class="btn btn-sm"
        >
          + {gettext("Document")}
        </button>
      </section>

      <datalist id="document-kinds">
        <option :for={kind <- @document_kinds} value={kind} />
      </datalist>

      <Itinerary.itinerary trip={@trip} today={@checklist.today} waits={@waits} />
    </Layouts.app>
    """
  end

  attr :leg, Leg, required: true

  @doc """
  Google Maps directions through the leg's stops, in parts when they are more
  than one link takes (`Labels.directions_urls/1`); also on the "Today" page.
  """
  def directions(assigns) do
    assigns = assign(assigns, :urls, Labels.directions_urls(assigns.leg.stops))

    ~H"""
    <div :if={@urls != []} id={"directions-#{@leg.id}"}>
      <a
        :if={length(@urls) == 1}
        href={hd(@urls)}
        target="_blank"
        rel="noopener"
        aria-label={gettext("Open in Google Maps: %{leg}", leg: @leg.name)}
        class="link inline-flex min-h-11 items-center"
      >
        {gettext("Open in Google Maps")}
      </a>
      <div :if={length(@urls) > 1} class="flex flex-wrap items-center gap-x-2">
        <span>
          {gettext("Google Maps takes up to %{count} stops per link on a phone; open it in parts:",
            count: Labels.directions_stops()
          )}
        </span>
        <a
          :for={{url, part} <- Enum.with_index(@urls, 1)}
          href={url}
          target="_blank"
          rel="noopener"
          aria-label={
            gettext("Open in Google Maps: %{leg}, part %{part} of %{count}",
              leg: @leg.name,
              part: part,
              count: length(@urls)
            )
          }
          class="link inline-flex min-h-11 items-center"
        >
          {gettext("Part %{part} of %{count}", part: part, count: length(@urls))}
        </a>
      </div>
    </div>
    """
  end

  # Sun at a driving day's first and last stop, and how much of its driving
  # hours fall in the dark (`Overlander.Trips.Daylight`).
  attr :id, :string, required: true
  attr :trip, :any, required: true
  attr :day, :any, required: true
  attr :daylight, :any, required: true

  defp daylight(%{daylight: reason} = assigns) when is_atom(reason) do
    ~H"""
    <p id={@id} class="text-sm text-muted">{Labels.no_daylight(@daylight)}</p>
    """
  end

  defp daylight(assigns) do
    ~H"""
    <div id={@id} class="space-y-1">
      <p :for={sun <- @daylight.stops}>{Labels.sun_times(@trip, @day, sun)}</p>
      <p :if={@daylight.dark == :no_hours} class="text-sm text-muted">
        {Labels.no_daylight(:no_hours)}
      </p>
      <p
        :if={@daylight.dark != :no_hours && Labels.dark(@daylight.dark)}
        id={"#{@id}-dark"}
        role="alert"
      >
        <.status level={:yellow} class="mr-1">{gettext("Driving in the dark")}</.status>
        {Labels.dark(@daylight.dark)}
      </p>
      <p class="text-sm text-muted">
        {gettext(
          "Dawn and dusk are civil twilight. Worked out from the date and position, accurate to a minute or two."
        )}
      </p>
    </div>
    """
  end

  attr :type, :string, required: true
  attr :item, :map, required: true
  attr :count, :integer, default: 0
  attr :movable, :boolean, default: true

  defp item_actions(assigns) do
    ~H"""
    <%!-- On a phone the actions take their own line and Remove its far end,
      apart from editing; on wider screens a gap keeps it apart. --%>
    <div class="flex flex-wrap items-center gap-1 max-sm:w-full" id={"actions-#{@type}-#{@item.id}"}>
      <button
        :if={@movable}
        phx-click="move"
        phx-value-type={@type}
        phx-value-id={@item.id}
        phx-value-position={@item.position - 1}
        disabled={@item.position == 1}
        aria-label={gettext("Move up")}
        class="btn btn-ghost btn-sm btn-square"
      >
        ↑
      </button>
      <button
        :if={@movable}
        phx-click="move"
        phx-value-type={@type}
        phx-value-id={@item.id}
        phx-value-position={@item.position + 1}
        disabled={@item.position == @count}
        aria-label={gettext("Move down")}
        class="btn btn-ghost btn-sm btn-square"
      >
        ↓
      </button>
      <button
        phx-click="edit"
        phx-value-type={@type}
        phx-value-id={@item.id}
        class="btn btn-ghost btn-sm"
      >
        {gettext("Edit")}
      </button>
      <button
        phx-click="delete"
        phx-value-type={@type}
        phx-value-id={@item.id}
        data-confirm={gettext("Remove? Everything inside goes too.")}
        class="btn btn-ghost btn-sm ms-auto sm:ms-6"
      >
        <.icon name="hero-trash" class="size-4" />
        {gettext("Remove")}
      </button>
    </div>
    """
  end

  # A leg's road: being looked up, found, not found or not asked (with a way to
  # ask again), or what it lacks to have one. A live region, so a screen
  # reader hears the road arrive.
  attr :leg, :map, required: true

  defp leg_road(assigns) do
    assigns = assign(assigns, drive: Leg.drive(assigns.leg))

    ~H"""
    <div :if={@drive || @leg.stops != []} class="flex flex-wrap items-center gap-2">
      <p id={"leg-road-#{@leg.id}"} role="status" class="flex items-center gap-2">
        <%= case @drive do %>
          <% nil -> %>
            <span class="text-muted">{gettext("Add one more stop to find the road.")}</span>
          <% :unknown -> %>
            <span class="loading loading-spinner loading-xs" aria-hidden="true"></span>
            <span>{Labels.leg_drive(:unknown)}</span>
          <% drive -> %>
            <.status
              level={Labels.leg_drive_level(drive)}
              icon={if(drive == :failed, do: "hero-signal-slash-mini")}
            >
              {Labels.leg_drive(drive)}
            </.status>
        <% end %>
      </p>
      <button
        :if={@drive == :failed}
        id={"retry-route-#{@leg.id}"}
        phx-click="retry_route"
        phx-value-id={@leg.id}
        aria-describedby={"leg-road-#{@leg.id}"}
        class="btn btn-sm"
      >
        {gettext("Try again now")}
      </button>
    </div>
    """
  end

  # A new stop's search, map and form, open until the owner closes it: after
  # each stop it empties for the next one and says what was added.
  attr :id, :string, required: true
  attr :picker, :string, required: true
  attr :form, :map, required: true
  attr :legs, :list, required: true
  attr :added, :string, default: nil

  defp add_stop(assigns) do
    ~H"""
    <div class={picker_grid()}>
      <.live_component
        module={StopPicker}
        id={@picker}
        form_id={@id}
        field={@form[:coordinates]}
        name_field={@form[:name]}
        legs={@legs}
      />
      <.form for={@form} id={@id} phx-change="change_add" phx-submit="create" class="space-y-2">
        <p :if={@added} id={"#{@id}-added"} role="status">
          <.status level={:green}>
            {gettext("%{name} added. Pick the next stop, or close.", name: @added)}
          </.status>
        </p>
        <.stop_fields form={@form} />
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm">{gettext("Add stop")}</button>
          <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">
            {gettext("Close")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr :form, :map, required: true

  defp stop_fields(assigns) do
    ~H"""
    <.input field={@form[:name]} label={gettext("Stop name")} required />
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
      <.input
        field={@form[:kind]}
        type="select"
        label={gettext("Type")}
        options={Labels.kind_options()}
      />
      <.input
        field={@form[:coordinates]}
        label={gettext("Coordinates (lat, lon)")}
        placeholder="-12.5, -45.25"
        required
      />
    </div>
    <.input field={@form[:notes]} type="textarea" label={gettext("Notes")} />
    """
  end

  attr :form, :map, required: true

  defp lodging_fields(assigns) do
    ~H"""
    <.input field={@form[:name]} label={gettext("Lodging name")} required />
    <.input
      field={@form[:coordinates]}
      label={gettext("Coordinates (lat, lon)")}
      placeholder="-12.5, -45.25"
      required
    />
    <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
      <.input
        field={@form[:nights]}
        type="number"
        min="1"
        max="365"
        label={gettext("Nights")}
        required
      />
      <.input field={@form[:check_in]} type="time" label={gettext("Check-in from")} />
      <.input field={@form[:check_out]} type="time" label={gettext("Check-out by")} />
    </div>
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
      <%!-- The lodging's, not the owner's: the browser offers none of theirs. --%>
      <.input field={@form[:address]} label={gettext("Address")} autocomplete="off" />
      <.input field={@form[:phone]} type="tel" label={gettext("Telephone")} autocomplete="off" />
    </div>
    <.input
      field={@form[:booking_url]}
      type="url"
      label={gettext("Booking link")}
      placeholder="https://"
    />
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
      <.input field={@form[:pet_policy]} label={gettext("Pets")} />
      <.input field={@form[:parking]} label={gettext("Parking")} />
    </div>
    """
  end

  attr :form, :map, required: true

  defp road_fields(assigns) do
    ~H"""
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
      <.input field={@form[:name]} label={gettext("Road name or number")} required />
      <.input
        field={@form[:state]}
        type="select"
        label={gettext("State")}
        options={Labels.road_state_options()}
      />
      <.input
        field={@form[:distance_km]}
        type="number"
        step="any"
        min="0"
        label={gettext("Distance (km)")}
      />
      <.input
        field={@form[:dual_carriageway_pct]}
        type="number"
        min="0"
        max="100"
        label={gettext("Dual carriageway (%)")}
      />
      <.input field={@form[:toll]} label={gettext("Toll")} />
      <.input field={@form[:operator]} label={gettext("Operator")} />
      <.input field={@form[:surface]} label={gettext("Surface")} />
      <.input field={@form[:checked_on]} type="date" label={gettext("Checked on")} />
    </div>
    <.input field={@form[:notes]} type="textarea" maxlength="500" label={gettext("Note")} />
    <.input
      field={@form[:sources]}
      type="textarea"
      value={sources_text(@form[:sources].value)}
      label={gettext("Source links, one per line")}
      placeholder="https://"
      inputmode="url"
    />
    """
  end

  # The links as the form shows them: one per line, or the text as typed.
  defp sources_text(links) when is_list(links), do: Enum.join(links, "\n")
  defp sources_text(text), do: text

  attr :form, :map, required: true

  defp contact_fields(assigns) do
    ~H"""
    <.input field={@form[:name]} label={gettext("Name")} required />
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
      <.input
        field={@form[:category]}
        type="select"
        label={gettext("Type")}
        options={Labels.category_options()}
      />
      <.input field={@form[:phone]} type="tel" label={gettext("Telephone")} autocomplete="off" />
      <.input field={@form[:city]} label={gettext("City")} />
      <.input field={@form[:country]} label={gettext("Country")} />
    </div>
    <.input
      field={@form[:coordinates]}
      label={gettext("Place (lat, lon), to find the nearest help on the road")}
      placeholder="-12.5, -45.25"
    />
    <.input field={@form[:open_24h]} type="checkbox" label={gettext("Open 24 h")} />
    <.input field={@form[:notes]} type="textarea" label={gettext("Notes")} />
    """
  end

  attr :form, :map, required: true

  defp document_fields(assigns) do
    ~H"""
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
      <.input field={@form[:kind]} label={gettext("Kind")} list="document-kinds" required />
      <.input
        field={@form[:owner]}
        type="select"
        label={gettext("Holder")}
        options={Labels.document_owner_options()}
      />
      <.input field={@form[:owner_name]} label={gettext("Holder's name")} />
      <.input field={@form[:valid_until]} type="date" label={gettext("Valid until")} />
    </div>
    <.input field={@form[:physical_location]} label={gettext("Where the paper copy is kept")} />
    """
  end

  defp form_buttons(assigns) do
    ~H"""
    <div class="flex gap-2">
      <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
      <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">{gettext("Cancel")}</button>
    </div>
    """
  end
end
