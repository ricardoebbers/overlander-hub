defmodule OverlanderWeb.TripLive.SplitPlanner do
  @moduledoc """
  The trip page's split into days (#119): the ordered places where the car
  could stop for the night (added, edited, reordered and removed like stops,
  with the same map and search), each with the road from the one before; the
  owner's limits; and the split `Overlander.Trips.day_split/1` proposes, each
  day with its driving time, arrival and daylight left, or why there is none
  (roads still missing, or the stretch that does not fit and the limit it
  breaks).

  Nothing changes until the owner reviews what applying does to each day
  (added, filled, already like this, hours that no longer match the sun and
  are kept unless they choose to refresh them (#184), or shaped by hand and
  kept unless they choose to replace it) and confirms; `Trips.apply_day_split/5` then writes
  it in one transaction, refusing a split that changed since it was shown.

  A component, like `StayCandidates`, so its forms and the review stay apart
  from the editor's; after a change it sends the editor `{SplitPlanner,
  :changed}` (or `{SplitPlanner, :applied, days}`), which reads the trip again
  and passes it back. Every record is looked up within the trip.
  """
  use OverlanderWeb, :live_component

  alias Overlander.Trips
  alias Overlander.Trips.{Leg, OvernightPlace, SplitLimits, Trip}
  alias OverlanderWeb.TripLive.{Labels, StopPicker}

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       editing: nil,
       form: nil,
       limits_form: nil,
       reviewing: nil,
       replace: false,
       refresh_sun: false,
       note: nil
     )}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    trip = socket.assigns.trip

    {:ok,
     socket
     |> assign(split: Trips.day_split(trip), limits: Trip.split_limits(trip))
     |> then(fn socket ->
       if socket.assigns.limits_form,
         do: socket,
         else: assign(socket, limits_form: to_form(Trips.change_split_limits(trip)))
     end)}
  end

  # ── Places ─────────────────────────────────────────────────────────────

  @impl true
  def handle_event("add_place", _, socket),
    do: {:noreply, open(socket, %OvernightPlace{})}

  def handle_event("edit_place", %{"id" => id}, socket),
    do: with_place(socket, id, &{:noreply, open(socket, &1)})

  # A late submit after the form closed does nothing.
  def handle_event("save_place", _params, %{assigns: %{editing: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("save_place", %{"overnight_place" => params}, socket) do
    %{scope: scope, trip: trip, editing: editing} = socket.assigns

    # Read again, so a place removed meanwhile (or of another trip) is not written.
    result =
      case editing do
        %OvernightPlace{id: nil} ->
          Trips.add_overnight_place(scope, trip, params)

        %OvernightPlace{id: id} ->
          with %OvernightPlace{} = place <- Trips.get_item(trip, :overnight_place, id),
               do: Trips.update_item(scope, place, params)
      end

    case result do
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, form: to_form(cs))}
      _ -> {:noreply, socket |> close() |> changed()}
    end
  end

  # What is typed lives here too, so a road arriving (which renders the
  # component again) never wipes it.
  def handle_event("change_place", %{"overnight_place" => params}, socket) do
    case socket.assigns.editing do
      nil ->
        {:noreply, socket}

      place ->
        form = place |> Trips.change_overnight_place(params) |> Map.put(:action, :validate)
        {:noreply, assign(socket, form: to_form(form))}
    end
  end

  def handle_event("cancel_place", _, socket), do: {:noreply, close(socket)}

  def handle_event("move_place", %{"id" => id, "position" => position}, socket) do
    with_place(socket, id, fn place ->
      :ok = Trips.move_item(socket.assigns.scope, place, to_int(position))
      {:noreply, changed(socket)}
    end)
  end

  def handle_event("remove_place", %{"id" => id}, socket) do
    with_place(socket, id, fn place ->
      {:ok, _} = Trips.delete_item(socket.assigns.scope, place)

      socket =
        if match?(%OvernightPlace{id: id} when id == place.id, socket.assigns.editing),
          do: close(socket),
          else: socket

      {:noreply, changed(socket)}
    end)
  end

  # ── Limits ─────────────────────────────────────────────────────────────

  def handle_event("change_limits", %{"split_limits" => params}, socket) do
    form =
      socket.assigns.trip |> Trips.change_split_limits(params) |> Map.put(:action, :validate)

    {:noreply, assign(socket, limits_form: to_form(form), note: nil)}
  end

  def handle_event("save_limits", %{"split_limits" => params}, socket) do
    case Trips.update_split_limits(socket.assigns.scope, socket.assigns.trip, params) do
      {:ok, trip} ->
        {:noreply,
         socket
         |> assign(limits_form: to_form(Trips.change_split_limits(trip)), note: :limits_saved)
         |> changed()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, limits_form: to_form(cs), note: nil)}
    end
  end

  # ── Review and apply ───────────────────────────────────────────────────

  # What is reviewed is the split shown now: applying refuses any other.
  def handle_event("review", _, %{assigns: %{split: {:ok, days}}} = socket),
    do: {:noreply, assign(socket, reviewing: days, replace: false, refresh_sun: false, note: nil)}

  def handle_event("review", _, socket), do: {:noreply, socket}

  def handle_event("replace", params, socket),
    do: {:noreply, assign(socket, replace: params["replace"] == "true")}

  def handle_event("refresh_sun", params, socket),
    do: {:noreply, assign(socket, refresh_sun: params["refresh_sun"] == "true")}

  def handle_event("cancel_review", _, socket),
    do: {:noreply, assign(socket, reviewing: nil, replace: false, refresh_sun: false)}

  def handle_event("apply", _, %{assigns: %{reviewing: nil}} = socket), do: {:noreply, socket}

  def handle_event("apply", _, socket) do
    %{scope: scope, trip: trip, reviewing: days, replace: replace?, refresh_sun: refresh?} =
      socket.assigns

    case Trips.apply_day_split(scope, trip, days, replace?, refresh?) do
      {:ok, written} ->
        send(self(), {__MODULE__, :applied, written})
        {:noreply, assign(socket, reviewing: nil, replace: false, refresh_sun: false, note: nil)}

      {:error, :changed} ->
        {:noreply,
         socket
         |> assign(reviewing: nil, replace: false, refresh_sun: false, note: :changed)
         |> changed()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, note: {:refused, reasons(cs)})}
    end
  end

  defp reasons(%Ecto.Changeset{errors: errors}),
    do: Enum.map_join(errors, "; ", fn {_field, error} -> translate_error(error) end)

  defp with_place(socket, id, fun) do
    case Trips.get_item(socket.assigns.trip, :overnight_place, to_int(id)) do
      nil -> {:noreply, changed(socket)}
      place -> fun.(place)
    end
  end

  defp open(socket, place),
    do: assign(socket, editing: place, form: to_form(Trips.change_overnight_place(place)))

  defp close(socket), do: assign(socket, editing: nil, form: nil)

  defp changed(socket) do
    send(self(), {__MODULE__, :changed})
    socket
  end

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> 0
    end
  end

  defp to_int(_value), do: 0

  # ── Rendering ──────────────────────────────────────────────────────────

  @impl true
  def render(assigns) do
    places = assigns.trip.overnight_places

    assigns =
      assign(assigns,
        places: places,
        stretches: Enum.zip(places, [nil | places]),
        # The places in order on the form's map, joined by straight lines.
        route: [%Leg{stops: places}]
      )

    ~H"""
    <section id={@id} class="space-y-4 print:hidden">
      <h2 class="text-xl font-semibold">{gettext("Split into days")}</h2>
      <p class="max-w-prose">
        {gettext(
          "List the places where the car could stop for the night, in order, and set your limits: the fewest days that keep within them are proposed below. Nothing changes until you apply it."
        )}
      </p>

      <h3 class="text-lg font-semibold">{gettext("Overnight places")}</h3>
      <p :if={@places == []} class="text-sm text-muted">
        {gettext("No places yet: add where the trip starts, the places in between and where it ends.")}
      </p>
      <ol id="split-places" class="space-y-4 border-l-2 ps-4">
        <li :for={{place, previous} <- @stretches} id={"split-place-#{place.id}"} class="space-y-2">
          <div class="flex flex-wrap items-center gap-2">
            <span class="flex-1 font-medium">{place.position}. {place.name}</span>
            <.tag :if={place.must_stop}>{gettext("Must stop")}</.tag>
            <span
              :if={@limits.stay_nearby and !Trips.stay_nearby?(@trip, place)}
              id={"split-no-stay-#{place.id}"}
            >
              <.status level={:yellow}>
                {gettext("No stay within %{km} km", km: Trips.stay_radius_km())}
              </.status>
            </span>
            <.place_actions place={place} count={length(@places)} myself={@myself} />
          </div>
          <p :if={previous} id={"split-stretch-#{place.id}"}>
            {stretch(previous, place)}
          </p>
          <.place_form
            :if={match?(%OvernightPlace{id: id} when id == place.id, @editing)}
            form={@form}
            form_id={"edit-split-place-#{place.id}"}
            route={@route}
            myself={@myself}
          />
        </li>
      </ol>
      <.place_form
        :if={match?(%OvernightPlace{id: nil}, @editing)}
        form={@form}
        form_id="add-split-place"
        route={@route}
        myself={@myself}
      />
      <button
        :if={!match?(%OvernightPlace{id: nil}, @editing)}
        id="show-add-split-place"
        phx-click="add_place"
        phx-target={@myself}
        class="btn btn-ghost btn-sm"
      >
        + {gettext("Place")}
      </button>

      <h3 class="text-lg font-semibold">{gettext("Limits")}</h3>
      <.form
        for={@limits_form}
        id="split-limits"
        phx-change="change_limits"
        phx-submit="save_limits"
        phx-target={@myself}
        class="max-w-2xl space-y-2"
      >
        <%!-- One hint for the row, so its three fields stay level. --%>
        <p id="split-limits-hint" class="text-sm text-muted">
          {gettext("Hours and minutes, such as 8:30")}
        </p>
        <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
          <.input
            field={@limits_form[:max_drive_minutes]}
            type="duration"
            aria-describedby="split-limits-hint"
            label={gettext("Most driving per day")}
            required
          />
          <.input
            field={@limits_form[:break_minutes]}
            type="duration"
            aria-describedby="split-limits-hint"
            label={gettext("Breaks per day")}
            required
          />
          <.input
            field={@limits_form[:daylight_minutes]}
            type="duration"
            aria-describedby="split-limits-hint"
            label={gettext("Daylight left on arrival")}
            required
          />
        </div>
        <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
          <.input
            field={@limits_form[:start]}
            type="select"
            label={gettext("Driving starts")}
            options={start_options()}
          />
          <.input
            field={@limits_form[:start_time]}
            type="time"
            label={gettext("Start time (when it is a fixed time)")}
          />
        </div>
        <%!-- A checkbox's label is short, and the rest is its hint under it. --%>
        <.input
          field={@limits_form[:stay_nearby]}
          type="checkbox"
          label={gettext("Sleep near a stay only")}
          hint={
            gettext(
              "When ticked, an overnight place needs a candidate stay or a chosen stay within %{km} km. The last place is where the trip ends and needs none.",
              km: Trips.stay_radius_km()
            )
          }
        />
        <button class="btn btn-primary btn-sm">{gettext("Save limits")}</button>
        <p :if={@note == :limits_saved} id="split-limits-saved" role="status">
          {gettext("Limits saved.")}
        </p>
      </.form>

      <h3 class="text-lg font-semibold">{gettext("Proposal")}</h3>
      <.proposal split={@split} trip={@trip} limits={@limits} />
      <p :if={@note == :changed} id="split-changed" role="alert">
        <.status level={:yellow}>
          {gettext("The proposal changed since you reviewed it. Check it and apply again.")}
        </.status>
      </p>
      <.error :if={match?({:refused, _}, @note)} id="split-refused" role="alert">
        {gettext("Not applied: %{reason}", reason: elem(@note, 1))}
      </.error>
      <%= if match?({:ok, _}, @split) and !@reviewing do %>
        <button
          :if={Enum.any?(elem(@split, 1), &(&1.action != :same))}
          id="split-review"
          phx-click="review"
          phx-target={@myself}
          class="btn btn-sm"
        >
          {gettext("Review and apply…")}
        </button>
        <p :if={Enum.all?(elem(@split, 1), &(&1.action == :same))} id="split-same">
          <.status level={:green}>{gettext("The days already follow this proposal.")}</.status>
        </p>
      <% end %>
      <.review
        :if={@reviewing}
        days={@reviewing}
        replace={@replace}
        refresh_sun={@refresh_sun}
        myself={@myself}
      />
    </section>
    """
  end

  attr :place, OvernightPlace, required: true
  attr :count, :integer, required: true
  attr :myself, :any, required: true

  # On a phone the actions take their own line and Remove its far end, as
  # elsewhere on the trip page.
  defp place_actions(assigns) do
    ~H"""
    <div
      class="flex flex-wrap items-center gap-1 max-sm:w-full"
      id={"split-place-actions-#{@place.id}"}
    >
      <button
        phx-click="move_place"
        phx-value-id={@place.id}
        phx-value-position={@place.position - 1}
        phx-target={@myself}
        disabled={@place.position == 1}
        aria-label={gettext("Move up")}
        class="btn btn-ghost btn-sm btn-square"
      >
        ↑
      </button>
      <button
        phx-click="move_place"
        phx-value-id={@place.id}
        phx-value-position={@place.position + 1}
        phx-target={@myself}
        disabled={@place.position == @count}
        aria-label={gettext("Move down")}
        class="btn btn-ghost btn-sm btn-square"
      >
        ↓
      </button>
      <button
        phx-click="edit_place"
        phx-value-id={@place.id}
        phx-target={@myself}
        aria-label={gettext("Edit %{item}", item: @place.name)}
        class="btn btn-ghost btn-sm"
      >
        {gettext("Edit")}
      </button>
      <button
        phx-click="remove_place"
        phx-value-id={@place.id}
        phx-target={@myself}
        data-confirm={gettext("Remove %{name}?", name: @place.name)}
        aria-label={gettext("Remove %{name}", name: @place.name)}
        class="btn btn-ghost btn-sm ms-auto sm:ms-6"
      >
        <.icon name="hero-trash" class="size-4" />
        {gettext("Remove")}
      </button>
    </div>
    """
  end

  attr :form, :any, required: true
  attr :form_id, :string, required: true
  attr :route, :list, required: true
  attr :myself, :any, required: true

  # A place's search and map beside its form on a laptop, above it on a phone.
  defp place_form(assigns) do
    ~H"""
    <div class="grid gap-4 lg:grid-cols-2 lg:items-start">
      <.live_component
        module={StopPicker}
        id={"picker-#{@form_id}"}
        form_id={@form_id}
        field={@form[:coordinates]}
        legs={@route}
      />
      <.form
        for={@form}
        id={@form_id}
        phx-change="change_place"
        phx-submit="save_place"
        phx-target={@myself}
        class="space-y-2"
      >
        <.input field={@form[:name]} label={gettext("Place name")} required />
        <.input
          field={@form[:coordinates]}
          label={gettext("Coordinates (lat, lon)")}
          placeholder="-12.5, -45.25"
          required
        />
        <.input
          field={@form[:must_stop]}
          type="checkbox"
          label={gettext("Must be an overnight stop")}
        />
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
          <button
            type="button"
            phx-click="cancel_place"
            phx-target={@myself}
            class="btn btn-ghost btn-sm"
          >
            {gettext("Cancel")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr :split, :any, required: true
  attr :trip, Trip, required: true
  attr :limits, SplitLimits, required: true
  attr :notes, :map, default: %{}, doc: "a line more under each day, by position (#203)"

  @doc """
  The proposed days of `Trips.day_split/1` with their figures, or why there
  are none; also the trip planner's (`TripLive.Plan`).
  """
  def proposal(%{split: {:ok, _}} = assigns) do
    ~H"""
    <ol id="split-proposal" class="divide-y">
      <li :for={day <- elem(@split, 1)} id={"split-day-#{day.position}"} class="space-y-2 py-2">
        <div class="flex flex-wrap items-center gap-2">
          <span class="flex-1 font-medium">
            {Labels.day_heading(@trip, day.position)}: {day.from.name} → {day.to.name}
          </span>
          <.tag id={"split-action-#{day.position}"}>{action(day.action)}</.tag>
        </div>
        <p :if={day.through != []}>
          {gettext("Through %{places}", places: Enum.map_join(day.through, ", ", & &1.name))}
        </p>
        <p id={"split-figures-#{day.position}"}>{figures(day, @limits)}</p>
        <p :if={@notes[day.position]} id={"split-note-#{day.position}"}>
          {@notes[day.position]}
        </p>
      </li>
    </ol>
    """
  end

  def proposal(%{split: {:error, {:missing, _}}} = assigns) do
    ~H"""
    <div id="split-missing" class="max-w-prose space-y-2" role="status">
      <p>{gettext("A proposal needs the road between each two places. Still missing:")}</p>
      <ul class="list-disc ps-5">
        <li :for={{from, to, why} <- elem(elem(@split, 1), 1)}>{missing(from, to, why)}</li>
      </ul>
    </div>
    """
  end

  def proposal(%{split: {:error, {:no_fit, from, to, position, reasons}}} = assigns) do
    assigns =
      assign(assigns,
        intro:
          gettext(
            "No split keeps within your limits. The farthest any split gets is %{from}; from there, the stretch to %{to} does not fit on day %{day}:",
            from: from.name,
            to: to.name,
            day: position
          ),
        reasons: Enum.map(reasons, &reason(&1, from, to, assigns.limits))
      )

    ~H"""
    <div id="split-no-fit" class="max-w-prose space-y-2" role="alert">
      <.status level={:red}>{@intro}</.status>
      <ul class="list-disc ps-5">
        <li :for={reason <- @reasons}>{reason}</li>
      </ul>
    </div>
    """
  end

  def proposal(%{split: {:error, reason}} = assigns) do
    assigns = assign(assigns, text: empty(reason))

    ~H"""
    <p id="split-empty" class="text-sm text-muted">{@text}</p>
    """
  end

  attr :days, :list, required: true
  attr :replace, :boolean, required: true
  attr :refresh_sun, :boolean, required: true
  attr :myself, :any, required: true

  defp review(assigns) do
    shaped = for day <- assigns.days, day.action == :shaped, do: day.position
    sun = for day <- assigns.days, day.action == :sun, do: day.position

    written =
      Enum.count(
        assigns.days,
        &(&1.action in [:new, :fill] or (&1.action == :shaped and assigns.replace))
      )

    assigns =
      assign(assigns,
        shaped: Enum.join(shaped, ", "),
        shaped_count: length(shaped),
        sun: Enum.join(sun, ", "),
        sun_count: length(sun),
        written: written,
        refreshed: if(assigns.refresh_sun, do: length(sun), else: 0)
      )

    ~H"""
    <div
      id="split-review-panel"
      role="region"
      aria-label={gettext("Review the split")}
      class="max-w-2xl space-y-2 rounded-box bg-base-200 p-4"
    >
      <p id="split-review-summary">
        <%!-- Only hours to refresh: say that, not "0 days". --%>
        <span :if={@written > 0 or @refreshed == 0}>
          {ngettext(
            "Applying writes the legs, stops and driving hours of %{count} day.",
            "Applying writes the legs, stops and driving hours of %{count} days.",
            @written
          )}
        </span>
        <span :if={@refreshed > 0}>
          {ngettext(
            "Applying moves the driving hours of %{count} day to the sun.",
            "Applying moves the driving hours of %{count} days to the sun.",
            @refreshed
          )}
        </span>
        {gettext(
          "Titles, notes, time zones, stays, candidates and required documents stay as they are."
        )}
      </p>
      <form :if={@sun != ""} id="split-sun" phx-change="refresh_sun" phx-target={@myself}>
        <p>
          {ngettext(
            "Day %{days} has the proposal's legs, but its driving hours are not the sun times of its date: they are kept unless you refresh them.",
            "Days %{days} have the proposal's legs, but their driving hours are not the sun times of their dates: they are kept unless you refresh them.",
            @sun_count,
            days: @sun
          )}
        </p>
        <.input
          id="split-refresh-sun"
          name="refresh_sun"
          type="checkbox"
          value={@refresh_sun}
          label={gettext("Refresh their hours from the sun")}
        />
      </form>
      <form :if={@shaped != ""} id="split-replace" phx-change="replace" phx-target={@myself}>
        <p>
          {ngettext(
            "You shaped day %{days} by hand: it is kept as it is unless you replace it.",
            "You shaped days %{days} by hand: they are kept as they are unless you replace them.",
            @shaped_count,
            days: @shaped
          )}
        </p>
        <.input
          id="split-replace-shaped"
          name="replace"
          type="checkbox"
          value={@replace}
          label={gettext("Replace the days I shaped")}
        />
      </form>
      <div class="flex flex-wrap gap-2">
        <button
          id="split-apply"
          phx-click="apply"
          phx-target={@myself}
          disabled={@written + @refreshed == 0}
          class="btn btn-primary btn-sm"
        >
          {gettext("Apply to the plan")}
        </button>
        <button phx-click="cancel_review" phx-target={@myself} class="btn btn-ghost btn-sm">
          {gettext("Cancel")}
        </button>
      </div>
    </div>
    """
  end

  # ── Words ──────────────────────────────────────────────────────────────

  @doc "When driving starts, as the limits form offers it."
  def start_options do
    [
      {gettext("At a fixed time"), "time"},
      {gettext("At sunrise"), "sunrise"},
      {gettext("At dawn"), "dawn"}
    ]
  end

  defp stretch(previous, place) do
    case OvernightPlace.drive(previous, place) do
      {metres, seconds} ->
        gettext("From %{place}: %{distance} · %{time} by road",
          place: previous.name,
          distance: Labels.distance(metres / 1000),
          time: Labels.duration(seconds)
        )

      :no_road ->
        gettext("From %{place}: no road found. Move one of them onto a road.",
          place: previous.name
        )

      :unknown ->
        gettext("From %{place}: road not known yet.", place: previous.name)
    end
  end

  defp missing(from, to, :no_road),
    do: gettext("%{from} → %{to}: no road found", from: from.name, to: to.name)

  defp missing(from, to, :unknown),
    do: gettext("%{from} → %{to}: not known yet", from: from.name, to: to.name)

  defp empty(:too_few),
    do: gettext("Add at least two places: where the trip starts and where it ends.")

  defp empty(:no_date),
    do: gettext("Set the departure date: each day's sun times depend on it.")

  defp action(:new), do: gettext("New day")
  defp action(:fill), do: gettext("Fills an empty day")
  defp action(:same), do: gettext("Already planned like this")
  defp action(:sun), do: gettext("Hours no longer match the sun")
  defp action(:shaped), do: gettext("You shaped this day")

  # "4 h 00 min driving · 400 km · on the road 06:12–11:12 · 7 h 20 min of
  # daylight left on arrival".
  defp figures(day, limits) do
    start = Labels.clock_at(day.start, day.from_zone)

    start =
      case limits.start do
        "sunrise" -> gettext("%{time} (sunrise)", time: start)
        "dawn" -> gettext("%{time} (dawn)", time: start)
        "time" -> start
      end

    daylight =
      if day.sunset == :up,
        do: gettext("the sun does not set"),
        else: gettext("%{time} of daylight left on arrival", time: Labels.duration(day.margin))

    Enum.join(
      [
        gettext("%{time} driving", time: Labels.duration(day.seconds)),
        Labels.distance(day.metres / 1000),
        gettext("on the road %{start}–%{end}",
          start: start,
          end: Labels.clock_at(day.arrival, day.to_zone)
        ),
        daylight
      ],
      " · "
    )
  end

  defp reason({:drive, seconds}, _from, _to, limits) do
    gettext("it takes %{time} of driving, more than your %{most}",
      time: Labels.duration(seconds),
      most: Labels.duration(limits.max_drive_minutes * 60)
    )
  end

  defp reason({:daylight, nil}, _from, to, _limits),
    do: gettext("the sun does not rise at %{place} that day", place: to.name)

  defp reason({:daylight, margin}, _from, _to, _limits) when margin < 0,
    do: gettext("it arrives %{time} after sunset", time: Labels.duration(-margin))

  defp reason({:daylight, margin}, _from, _to, limits) do
    gettext("it arrives with %{left} of daylight left, less than your %{want}",
      left: Labels.duration(margin),
      want: Labels.duration(limits.daylight_minutes * 60)
    )
  end

  defp reason(:past_midnight, _from, _to, _limits), do: gettext("it arrives after midnight")

  defp reason(:no_start, from, _to, %{start: "dawn"}),
    do: gettext("there is no dawn at %{place} that day", place: from.name)

  defp reason(:no_start, from, _to, _limits),
    do: gettext("there is no sunrise at %{place} that day", place: from.name)

  defp reason(:no_stay, _from, to, _limits),
    do:
      gettext("%{place} has no candidate stay or stay within %{km} km",
        place: to.name,
        km: Trips.stay_radius_km()
      )
end
