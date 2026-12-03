defmodule OverlanderWeb.TripLive.History do
  @moduledoc """
  A trip's history (#10, ADR 0021), owner only: every change, newest first,
  a page at a time with "Show older changes". Each line says
  in words what was done to which item (named and numbered as it was then),
  who did it and when (on the trip's clock), and for an edit each field's
  value before and after. A removal, and a leg a day split replaced (#188),
  has "Undo", which puts the item back in its place with all it held
  (`Trips.undo_change/2`; a replaced leg at its old number on the day, the
  split's legs staying), or says why it cannot.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Trips
  alias Overlander.Trips.Change
  alias OverlanderWeb.TripLive.Labels

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    trip =
      case Integer.parse(id) do
        {trip_id, ""} -> Trips.get_trip(socket.assigns.current_scope, trip_id)
        _ -> nil
      end

    case trip do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Trip not found."))
         |> push_navigate(to: ~p"/trips")}

      trip ->
        {:ok,
         socket
         |> assign(trip: trip, page_title: gettext("History: %{trip}", trip: trip.name))
         |> stream(:changes, [])
         |> load_page(nil)}
    end
  end

  @impl true
  def handle_event("more", _, socket), do: {:noreply, load_page(socket, socket.assigns.oldest)}

  def handle_event("undo", %{"id" => id}, socket) do
    %{current_scope: scope, trip: trip} = socket.assigns

    with {id, ""} <- Integer.parse(to_string(id)),
         %Change{} = change <- Trips.get_change(trip, id) do
      case Trips.undo_change(scope, change) do
        {:ok, undone} ->
          {:noreply,
           socket
           |> show_undone(%{change | undone_at: undone.undone_at})
           |> put_flash(:info, gettext("Put back: %{item}.", item: subject(change)))}

        {:error, reason} ->
          {:noreply,
           socket
           |> stream_insert(:changes, Trips.get_change(trip, id))
           |> put_flash(:error, refusal(reason))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  # A checklist item's restore marks all its removal lines undone (another
  # tab may have written two): the page starts again from the newest.
  defp show_undone(socket, %Change{item_type: "checklist_item"}),
    do: load_page(socket, nil, reset: true)

  defp show_undone(socket, change) do
    [restored | _] = Trips.list_changes(socket.assigns.current_scope, socket.assigns.trip)

    socket
    |> stream_insert(:changes, change)
    |> stream_insert(:changes, restored, at: 0)
  end

  # One line more than a page says whether there are older ones.
  defp load_page(socket, before, opts \\ []) do
    %{current_scope: scope, trip: trip} = socket.assigns

    {page, older} =
      scope
      |> Trips.list_changes(trip, before, Trips.history_page() + 1)
      |> Enum.split(Trips.history_page())

    socket
    |> stream(:changes, page, opts)
    |> assign(oldest: page |> List.last() |> then(&(&1 && &1.id)) || before, more?: older != [])
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.link
        id="back-to-trip"
        navigate={~p"/trips/#{@trip.id}"}
        class="link inline-flex min-h-11 items-center text-sm"
      >
        ← {@trip.name}
      </.link>

      <.header>
        {gettext("History")}
        <:subtitle>
          {gettext(
            "Every change to the trip, newest first, on the trip's clock (%{zone}). A removal can be undone: it comes back in its place with all it held.",
            zone: @trip.time_zone
          )}
        </:subtitle>
      </.header>

      <ol id="history" phx-update="stream" class="divide-y">
        <li id="history-empty" class="hidden py-3 text-base-content/70 only:block">
          {gettext("No changes yet.")}
        </li>
        <li
          :for={{dom_id, change} <- @streams.changes}
          id={dom_id}
          data-action={change.action}
          data-undone={to_string(change.undone_at != nil)}
          class="flex flex-wrap items-start gap-x-4 gap-y-2 py-3"
        >
          <div class="min-w-0 flex-1 space-y-1">
            <p class="flex flex-wrap items-center gap-2">
              <span class="badge badge-outline badge-sm">{action(change.action)}</span>
              <span class="font-medium break-words">{subject(change)}</span>
            </p>
            <p class="text-sm text-base-content/70">
              {who(change)} ·
              <time datetime={DateTime.to_iso8601(change.inserted_at)}>
                {at(@trip, change.inserted_at)}
              </time>
            </p>
            <ul :if={details(change) != []} class="text-sm space-y-0.5">
              <li :for={detail <- details(change)} class="break-words">{detail}</li>
            </ul>
            <p :if={change.undone_at} class="text-sm">
              <.status level={:grey}>
                {gettext("Undone %{when}", when: at(@trip, change.undone_at))}
              </.status>
            </p>
          </div>
          <button
            :if={change.action in ~w(removed replaced) and is_nil(change.undone_at)}
            id={"undo-#{change.id}"}
            phx-click="undo"
            phx-value-id={change.id}
            aria-label={gettext("Undo: %{item}", item: subject(change))}
            class="btn btn-sm max-sm:w-full"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" />
            {gettext("Undo")}
          </button>
        </li>
      </ol>

      <button :if={@more?} id="history-more" phx-click="more" class="btn btn-sm max-sm:w-full">
        {gettext("Show older changes")}
      </button>
    </Layouts.app>
    """
  end

  # ── Words ──────────────────────────────────────────────────────────────

  # Nouns rather than participles, so no language has to agree them with the item.
  defp action("added"), do: pgettext("history", "Added")
  defp action("edited"), do: pgettext("history", "Edited")
  defp action("moved"), do: pgettext("history", "Moved")
  defp action("removed"), do: pgettext("history", "Removed")
  defp action("replaced"), do: pgettext("history", "Replaced by the split into days")
  defp action("restored"), do: pgettext("history", "Put back")
  defp action("picked"), do: pgettext("history", "Picked from the candidates")
  defp action("started"), do: pgettext("history", "Trip started")
  defp action("finished"), do: pgettext("history", "Trip finished")
  defp action("imported"), do: pgettext("history", "Imported")
  defp action("applied"), do: pgettext("history", "Applied")
  defp action(other), do: other

  # The item as it was called then, on the day it was on then.
  defp subject(%Change{day: nil} = change), do: item(change)
  defp subject(%Change{item_type: "day"} = change), do: item(change)

  defp subject(%Change{day: day} = change),
    do: gettext("Day %{n}", n: day) <> " · " <> item(change)

  defp item(%Change{item_type: "day", day: n, label: nil}), do: gettext("Day %{n}", n: n)

  defp item(%Change{item_type: "day", day: n, label: title}),
    do: gettext("Day %{n}", n: n) <> " · " <> quoted(title)

  defp item(%Change{item_type: "trip", label: name}),
    do: gettext("Trip %{name}", name: quoted(name))

  defp item(%Change{item_type: "leg", label: name}),
    do: gettext("Leg %{name}", name: quoted(name))

  defp item(%Change{item_type: "stop", label: name}),
    do: gettext("Stop %{name}", name: quoted(name))

  defp item(%Change{item_type: "lodging", label: name}),
    do: gettext("Stay %{name}", name: quoted(name))

  defp item(%Change{item_type: "stay_candidate", label: name}),
    do: gettext("Candidate stay %{name}", name: quoted(name))

  defp item(%Change{item_type: "contact", label: name}),
    do: gettext("Contact %{name}", name: quoted(name))

  defp item(%Change{item_type: "traveller", label: name}),
    do: gettext("Traveller %{name}", name: quoted(name))

  defp item(%Change{item_type: "document", label: name}),
    do: gettext("Document %{name}", name: quoted(name))

  defp item(%Change{item_type: "requirement", label: kind}),
    do: gettext("Required document %{name}", name: quoted(kind))

  defp item(%Change{item_type: "road", label: name}),
    do: gettext("Road %{name}", name: quoted(name))

  defp item(%Change{item_type: "overnight_place", label: name}),
    do: gettext("Overnight place %{name}", name: quoted(name))

  defp item(%Change{item_type: "holiday", label: name}),
    do: gettext("Holiday %{name}", name: quoted(name))

  defp item(%Change{item_type: "checklist_item", label: label}),
    do: gettext("Before departure: %{name}", name: quoted(label))

  defp item(%Change{item_type: "split_limits"}), do: gettext("Limits of the split into days")
  defp item(%Change{item_type: "day_split"}), do: gettext("Split into days")
  defp item(%Change{item_type: type}), do: type

  defp quoted(text), do: "“#{text}”"

  defp who(%Change{user: %{name: name}}), do: name
  defp who(%Change{action: "started"}), do: gettext("Automatically, at the departure time")
  defp who(_change), do: gettext("A person no longer on the list")

  defp at(trip, instant) do
    local = DateTime.shift_zone!(instant, trip.time_zone)
    Labels.date(DateTime.to_date(local)) <> " " <> Calendar.strftime(local, "%H:%M")
  end

  defp details(%Change{action: "applied", diff: %{"days" => days}}),
    do: [ngettext("%{count} day planned", "%{count} days planned", days)]

  defp details(%Change{action: "replaced", undone_at: nil}),
    do: [gettext("Undo puts the leg back in its old place on the day; the split's legs stay.")]

  defp details(%Change{action: action, diff: diff, item_type: type})
       when action in ~w(edited moved picked) and is_map(diff) do
    diff
    |> Enum.sort_by(fn {field, _} -> field end)
    |> Enum.map(fn {field, [before, now]} ->
      gettext("%{field}: %{before} → %{after}",
        field: field(type, field),
        before: value(type, field, before),
        after: value(type, field, now)
      )
    end)
  end

  defp details(_change), do: []

  defp refusal(:already_undone), do: gettext("This was already undone.")
  defp refusal(:not_undoable), do: gettext("Only a removal can be undone.")

  defp refusal(:parent_gone),
    do: gettext("What it belonged to is gone. Undo that removal first, then this one.")

  defp refusal(:day_has_stay),
    do: gettext("The day has another stay now. Remove it first to put this one back.")

  defp refusal({:overlaps, day}),
    do:
      gettext(
        "It would share a night with the stay that starts on day %{day}. Change one of them first.",
        day: day
      )

  defp refusal(:not_border_day),
    do: gettext("The day is no longer a border day. Mark it as one first.")

  defp refusal(:already_there), do: gettext("It is already on the trip again.")

  defp refusal({:expires, day}),
    do:
      gettext(
        "It expires before day %{day}, a border day that requires it. Remove that requirement or change the date first.",
        day: day
      )

  defp refusal(:forbidden), do: gettext("Only the owner can do this.")

  # ── Fields and values ──────────────────────────────────────────────────

  # The words the trip's forms use for each field.
  defp field(_type, "position"), do: gettext("Position")
  defp field("trip", "name"), do: gettext("Name")
  defp field("trip", "time_zone"), do: gettext("Time zone at the origin")
  defp field("split_limits", "start"), do: gettext("Driving starts")
  defp field("checklist_item", "category"), do: gettext("Category")
  defp field("checklist_item", "date"), do: gettext("Due by")
  defp field("checklist_item", "days_before"), do: gettext("Days before")
  defp field("document", "kind"), do: gettext("Kind")
  defp field("document", "owner"), do: gettext("Holder")
  defp field("road", "notes"), do: gettext("Note")
  defp field("road", "checked_on"), do: gettext("Checked on")
  defp field("stay_candidate", "checked_on"), do: gettext("Figures checked on")
  defp field("stay_candidate", "booking_url"), do: gettext("Link")
  defp field("holiday", "kind"), do: gettext("Type")
  defp field("holiday", "starts_on"), do: gettext("From")
  defp field("holiday", "ends_on"), do: gettext("To (blank: one day)")
  defp field(_type, field), do: field(field)

  defp field("name"), do: gettext("Name")
  defp field("title"), do: gettext("Day title")
  defp field("notes"), do: gettext("Notes")
  defp field("is_border_day"), do: gettext("Border day (crosses into another country)")
  defp field("drive_start"), do: gettext("Driving starts")
  defp field("drive_end"), do: gettext("Driving ends")
  defp field("time_zone"), do: gettext("Time zone")
  defp field("end_time_zone"), do: gettext("Time zone where the day ends")
  defp field("departure_date"), do: gettext("Departure date")
  defp field("departure_time"), do: gettext("Departure time")
  defp field("road_check_days"), do: gettext("Check a road's information again after (days)")
  defp field("holidays_checked_on"), do: gettext("Calendar checked on")
  defp field("leaving_country"), do: gettext("Country left")
  defp field("entering_country"), do: gettext("Country entered")
  defp field("kind"), do: gettext("Type")
  defp field("lat"), do: gettext("Latitude")
  defp field("lon"), do: gettext("Longitude")
  defp field("nights"), do: gettext("Nights")
  defp field("check_in"), do: gettext("Check-in from")
  defp field("check_out"), do: gettext("Check-out by")
  defp field("address"), do: gettext("Address")
  defp field("phone"), do: gettext("Telephone")
  defp field("booking_url"), do: gettext("Booking link")
  defp field("pet_policy"), do: gettext("Pets")
  defp field("parking"), do: gettext("Parking")
  defp field("category"), do: gettext("Type")
  defp field("country"), do: gettext("Country")
  defp field("city"), do: gettext("City")
  defp field("open_24h"), do: gettext("Open 24 h")
  defp field("owner_name"), do: gettext("Holder's name")
  defp field("valid_until"), do: gettext("Valid until")
  defp field("physical_location"), do: gettext("Where the paper copy is kept")
  defp field("distance_km"), do: gettext("Distance (km)")
  defp field("dual_carriageway_pct"), do: gettext("Dual carriageway (%)")
  defp field("toll"), do: gettext("Toll")
  defp field("operator"), do: gettext("Operator")
  defp field("surface"), do: gettext("Surface")
  defp field("state"), do: gettext("State")
  defp field("sources"), do: gettext("Source links")
  defp field("rating"), do: gettext("Rating")
  defp field("reviews"), do: gettext("Reviews")
  defp field("price_per_night"), do: gettext("Price per night")
  defp field("currency"), do: gettext("Currency")
  defp field("air_conditioning"), do: gettext("Air conditioning")
  defp field("centre_km"), do: gettext("Distance from the town centre (km)")
  defp field("favourite"), do: gettext("Favourite")
  defp field("supermarkets"), do: gettext("Supermarkets")
  defp field("must_stop"), do: gettext("Must be an overnight stop")
  defp field("label"), do: gettext("To do")
  defp field("done"), do: gettext("Done")
  defp field("deadline"), do: gettext("Deadline")
  defp field("from_date"), do: gettext("Not before (optional)")
  defp field("from_days_before"), do: gettext("Not before: days before (optional)")
  defp field("max_drive_minutes"), do: gettext("Most driving per day (minutes)")
  defp field("break_minutes"), do: gettext("Breaks per day (minutes)")
  defp field("daylight_minutes"), do: gettext("Daylight left on arrival (minutes)")
  defp field("start_time"), do: gettext("Start time (when it is a fixed time)")
  defp field("stay_nearby"), do: gettext("Sleep near a stay only")
  defp field(other), do: other

  defp value(_type, _field, nil), do: gettext("(blank)")
  defp value(_type, _field, true), do: gettext("yes")
  defp value(_type, _field, false), do: gettext("no")
  defp value("stop", "kind", kind), do: Labels.kind(kind)
  defp value("contact", "category", category), do: Labels.category(category)
  defp value("road", "state", state), do: Labels.road_state(state)
  defp value("document", "owner", owner), do: Labels.document_owner(owner)
  defp value("holiday", "kind", kind), do: Labels.holiday_kind(kind)
  defp value("checklist_item", "deadline", "date"), do: gettext("On a date")
  defp value("checklist_item", "deadline", "departure"), do: gettext("Days before departure")
  defp value("checklist_item", "deadline", "day"), do: gettext("Days before a trip day")
  defp value("split_limits", "start", "time"), do: gettext("At a fixed time")
  defp value("split_limits", "start", "sunrise"), do: gettext("At sunrise")
  defp value("split_limits", "start", "dawn"), do: gettext("At dawn")

  defp value(type, field, list) when is_list(list),
    do: if(list == [], do: value(type, field, nil), else: Enum.map_join(list, ", ", &entry/1))

  defp value(_type, _field, text) when is_binary(text) do
    cond do
      text =~ ~r/^\d{2}:\d{2}:\d{2}$/ -> String.slice(text, 0, 5)
      match?({:ok, _}, Date.from_iso8601(text)) -> Labels.date(Date.from_iso8601!(text))
      String.length(text) > 120 -> String.slice(text, 0, 120) <> "…"
      true -> text
    end
  end

  defp value(_type, _field, other), do: to_string(other)

  # A supermarket by its name; a source link as it is.
  defp entry(%{"name" => name}), do: name
  defp entry(other), do: to_string(other)
end
