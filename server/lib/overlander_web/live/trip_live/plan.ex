defmodule OverlanderWeb.TripLive.Plan do
  @moduledoc """
  Plans a new trip from an origin and a destination (#203, ADR 0025): the
  owner places the origin, optional via points (to keep the road on the roads
  they prefer) and the destination with the stop picker (`StopPicker`), and
  gives the departure, the day split's limits and the fewest lodgings a town
  needs to be slept in. `Overlander.Trips.Planner.find/2` then asks OSRM and
  OpenStreetMap, off this process (`start_async/3`), telling each step as it
  goes; a service that does not answer is named, with a way to try again.

  The proposal (`Planner.propose/6`, pure) shows the road and its estimated
  share of good roads, the days on the trip map (`TripMap`) and as the
  editor's split shows them (`SplitPlanner.proposal/1`), and the towns along
  the road, any of which the owner can make a night or leave out. Changing
  that, or a limit, proposes again without asking the services; moving a
  point asks again. When no split fits, the villages along the stretch the
  split names are asked for once (`Planner.find_villages/3`, #209), off this
  process too, and join the towns. Nothing is stored until "Save the trip", which writes it
  all at once (`Overlander.Trips.create_planned_trip/3`) and opens the editor.
  """
  use OverlanderWeb, :live_view

  alias Overlander.Trips
  alias Overlander.Trips.{Leg, OvernightPlace, Planner, PlanRequest, RoadRoute}
  alias OverlanderWeb.TripLive.{Labels, SplitPlanner, StopPicker, TripMap}

  @max_vias RoadRoute.max_plan_points() - 2

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Plan a trip"),
       form: to_form(PlanRequest.changeset(PlanRequest.new(), %{}), as: :plan),
       origin: nil,
       destination: nil,
       vias: [],
       editing: nil,
       point_form: nil,
       status: :idle,
       progress: nil,
       asked: nil,
       found: nil,
       request: nil,
       forced: MapSet.new(),
       dropped: MapSet.new(),
       plan: nil,
       # A point or the form changed since the plan was asked for: the plan
       # shown (and saved) is only ever the one for what the page shows.
       changed: false,
       map_trip: nil,
       map_data: "[]",
       map_view: nil,
       map_colour: "day",
       note: nil
     )}
  end

  # ── The request ────────────────────────────────────────────────────────

  @impl true
  def handle_event("validate", %{"plan" => params}, socket) do
    form =
      PlanRequest.new()
      |> PlanRequest.changeset(params)
      |> Map.put(:action, :validate)
      |> to_form(as: :plan)

    {:noreply, socket |> assign(form: form, note: nil) |> stale()}
  end

  def handle_event("plan", %{"plan" => params}, socket) do
    changeset = PlanRequest.changeset(PlanRequest.new(), params)
    %{origin: origin, destination: destination, vias: vias} = socket.assigns

    case Ecto.Changeset.apply_action(changeset, :insert) do
      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :plan))}

      {:ok, _request} when origin == nil or destination == nil ->
        {:noreply, assign(socket, form: to_form(changeset, as: :plan), note: :points_missing)}

      {:ok, request} ->
        socket = assign(socket, form: to_form(changeset, as: :plan), note: nil)
        points = [origin | vias] ++ [destination]

        found = socket.assigns.found

        # Only where the points are needs the services: a limit or a name is
        # planned again here.
        if found && spots(found.points) == spots(points),
          do:
            {:noreply,
             socket
             |> assign(
               status: :found,
               asked: {request, points},
               changed: false,
               request: request,
               found: %{found | points: points}
             )
             |> propose()},
          else: {:noreply, find(socket, request, points)}
    end
  end

  def handle_event(
        "retry",
        _,
        %{assigns: %{asked: {request, points}, status: {:failed, _}, found: found}} = socket
      ) do
    # The road was found and only its villages failed: they are asked again.
    if found && spots(found.points) == spots(points),
      do: {:noreply, socket |> assign(status: :found) |> propose()},
      else: {:noreply, find(socket, request, points)}
  end

  def handle_event("retry", _, socket), do: {:noreply, socket}

  # ── The points ─────────────────────────────────────────────────────────

  def handle_event("edit_point", %{"point" => key}, socket) do
    case point(socket, key) do
      :error ->
        {:noreply, socket}

      place ->
        form = to_form(Trips.change_overnight_place(place || %OvernightPlace{}))
        {:noreply, assign(socket, editing: key, point_form: form)}
    end
  end

  def handle_event("change_point", %{"overnight_place" => params}, socket) do
    case socket.assigns.editing do
      nil ->
        {:noreply, socket}

      _key ->
        form =
          %OvernightPlace{}
          |> Trips.change_overnight_place(params)
          |> Map.put(:action, :validate)

        {:noreply, assign(socket, point_form: to_form(form))}
    end
  end

  # A late submit after the form closed does nothing.
  def handle_event("save_point", _params, %{assigns: %{editing: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("save_point", %{"overnight_place" => params}, socket) do
    changeset = Trips.change_overnight_place(%OvernightPlace{}, Map.delete(params, "must_stop"))

    case Ecto.Changeset.apply_action(changeset, :insert) do
      {:ok, place} ->
        {:noreply, socket |> put_point(socket.assigns.editing, place) |> close_point() |> stale()}

      {:error, changeset} ->
        {:noreply, assign(socket, point_form: to_form(changeset))}
    end
  end

  def handle_event("cancel_point", _, socket), do: {:noreply, close_point(socket)}

  def handle_event("remove_via", %{"point" => "via-" <> n}, socket) do
    case via_index(socket, n) do
      nil ->
        {:noreply, socket}

      index ->
        {:noreply,
         socket
         |> assign(vias: List.delete_at(socket.assigns.vias, index))
         |> close_point()
         |> stale()}
    end
  end

  def handle_event("remove_via", _, socket), do: {:noreply, socket}

  # ── The towns ──────────────────────────────────────────────────────────

  def handle_event("force", %{"id" => id}, socket),
    do: town_choice(socket, id, &{MapSet.put(&1, &3), MapSet.delete(&2, &3)})

  def handle_event("drop", %{"id" => id}, socket),
    do: town_choice(socket, id, &{MapSet.delete(&1, &3), MapSet.put(&2, &3)})

  def handle_event("reset", %{"id" => id}, socket),
    do: town_choice(socket, id, &{MapSet.delete(&1, &3), MapSet.delete(&2, &3)})

  # ── Saving ─────────────────────────────────────────────────────────────

  def handle_event("save", _, %{assigns: %{plan: %{split: {:ok, days}, trip: trip}}} = socket) do
    case Trips.create_planned_trip(socket.assigns.current_scope, trip, days) do
      {:ok, trip} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Trip planned and saved."))
         |> push_navigate(to: ~p"/trips/#{trip.id}")}

      {:error, :changed} ->
        {:noreply, assign(socket, note: :changed)}

      {:error, %Ecto.Changeset{errors: errors}} ->
        reason = Enum.map_join(errors, "; ", fn {_field, error} -> translate_error(error) end)
        {:noreply, assign(socket, note: {:refused, reason})}

      {:error, _other} ->
        {:noreply, assign(socket, note: {:refused, gettext("not allowed")})}
    end
  end

  def handle_event("save", _, socket), do: {:noreply, socket}

  # ── Trip map ───────────────────────────────────────────────────────────

  def handle_event("map_day", params, %{assigns: %{map_trip: %{} = trip}} = socket),
    do: {:noreply, assign(socket, map_view: TripMap.view(trip, {:day, to_int(params["id"])}))}

  def handle_event(
        "map_view",
        %{"map" => %{"view" => view}},
        %{assigns: %{map_trip: %{}}} = socket
      ),
      do: {:noreply, assign(socket, map_view: TripMap.view(socket.assigns.map_trip, view))}

  def handle_event("map_options", %{"map" => %{"colour" => colour}}, socket),
    do: {:noreply, assign(socket, map_colour: TripMap.colour(colour))}

  # Anything else a client sends changes nothing on the map.
  def handle_event(event, _params, socket) when event in ~w(map_day map_view map_options),
    do: {:noreply, socket}

  # ── Asking the services ────────────────────────────────────────────────

  @impl true
  def handle_info({:plan_progress, step}, socket), do: {:noreply, assign(socket, progress: step)}

  @impl true
  def handle_async(:find, {:ok, {:ok, found}}, socket) do
    {request, points} = socket.assigns.asked

    socket =
      assign(socket,
        status: :found,
        found: Map.put(found, :points, points),
        request: request,
        forced: MapSet.new(),
        dropped: MapSet.new()
      )

    # Changed while asking: the road is kept for "Plan the trip", not shown.
    {:noreply, if(socket.assigns.changed, do: socket, else: propose(socket))}
  end

  def handle_async(:find, {:ok, {:error, reason}}, socket), do: failed(socket, reason)
  def handle_async(:find, {:exit, _reason}, socket), do: failed(socket, :stopped)

  # A search for other points started since (and cancelled this one): the
  # page is that search's.
  def handle_async(:villages, result, %{assigns: %{found: found, asked: {_, points}}} = socket) do
    if spots(found.points) == spots(points),
      do: villages_found(socket, result),
      else: {:noreply, socket}
  end

  defp villages_found(socket, {:ok, {:ok, found}}) do
    socket = assign(socket, status: :found, found: found)
    {:noreply, if(socket.assigns.changed, do: socket, else: propose(socket))}
  end

  # Overpass for the villages, or OSRM for the drives into them (#210).
  defp villages_found(socket, {:ok, {:error, {service, _}}}),
    do: failed(socket, {service, :villages})

  defp villages_found(socket, {:exit, _reason}), do: failed(socket, :stopped)

  # Changed while asking: a retry would ask for the old inputs.
  defp failed(%{assigns: %{changed: true}} = socket, _reason),
    do: {:noreply, assign(socket, status: :idle)}

  defp failed(socket, reason), do: {:noreply, assign(socket, status: {:failed, reason})}

  defp find(socket, request, points) do
    lv = self()

    socket
    # An earlier search still running would keep its place in the services'
    # queues and keep reporting its steps: it stops here.
    |> cancel_async(:find)
    |> cancel_async(:villages)
    |> assign(
      status: :working,
      progress: nil,
      asked: {request, points},
      plan: nil,
      changed: false,
      note: nil
    )
    |> start_async(:find, fn -> Planner.find(points, &send(lv, {:plan_progress, &1})) end)
  end

  defp propose(socket) do
    %{found: found, request: request, forced: forced, dropped: dropped} = socket.assigns
    [origin | _] = found.points

    plan =
      Planner.propose(
        found,
        request,
        named(origin),
        named(List.last(found.points)),
        forced,
        dropped
      )

    map_trip = Planner.map_trip(plan)

    socket =
      assign(socket,
        plan: plan,
        map_trip: map_trip,
        map_data: TripMap.data(map_trip),
        map_view: TripMap.view(map_trip, socket.assigns.map_view)
      )

    case plan.village_stretches do
      [] ->
        assign(socket, status: :found)

      # No split fits and a stretch without candidates was never searched for
      # villages: they are asked for, and the plan proposed again with them.
      # Should they not come, this plan is shown, its towns still to choose.
      stretches ->
        lv = self()

        socket
        |> cancel_async(:villages)
        |> assign(status: :working, progress: nil)
        |> start_async(:villages, fn ->
          Planner.find_villages(found, stretches, &send(lv, {:plan_progress, &1}))
        end)
    end
  end

  defp spots(points), do: Enum.map(points, &{&1.lat, &1.lon})

  defp named(place), do: %{name: place.name, lat: place.lat, lon: place.lon}

  defp town_choice(%{assigns: %{found: %{towns: towns}, plan: %{}}} = socket, id, choose) do
    id = to_int(id)

    if Enum.any?(towns, &(&1.id == id)) do
      {forced, dropped} = choose.(socket.assigns.forced, socket.assigns.dropped, id)
      {:noreply, socket |> assign(forced: forced, dropped: dropped, note: nil) |> propose()}
    else
      {:noreply, socket}
    end
  end

  defp town_choice(socket, _id, _choose), do: {:noreply, socket}

  # ── Points ─────────────────────────────────────────────────────────────

  # The point a key names: nil when not set yet, :error for no such point.
  defp point(socket, "origin"), do: socket.assigns.origin
  defp point(socket, "destination"), do: socket.assigns.destination

  defp point(socket, "new-via"),
    do: if(length(socket.assigns.vias) < @max_vias, do: nil, else: :error)

  defp point(socket, "via-" <> n) do
    case via_index(socket, n) do
      nil -> :error
      index -> Enum.at(socket.assigns.vias, index)
    end
  end

  defp point(_socket, _key), do: :error

  defp via_index(socket, n) do
    case Integer.parse(n) do
      {n, ""} when n >= 1 and n <= length(socket.assigns.vias) -> n - 1
      _ -> nil
    end
  end

  defp put_point(socket, "origin", place), do: assign(socket, origin: place)
  defp put_point(socket, "destination", place), do: assign(socket, destination: place)

  defp put_point(socket, "new-via", place) do
    if length(socket.assigns.vias) < @max_vias,
      do: assign(socket, vias: socket.assigns.vias ++ [place]),
      else: socket
  end

  defp put_point(socket, "via-" <> n, place) do
    case via_index(socket, n) do
      nil -> socket
      index -> assign(socket, vias: List.replace_at(socket.assigns.vias, index, place))
    end
  end

  defp close_point(socket), do: assign(socket, editing: nil, point_form: nil)

  # What the plan was made from changed: it goes, and so does "Try again"
  # with the old inputs, until "Plan the trip" again.
  defp stale(socket) do
    status =
      if match?({:failed, _}, socket.assigns.status), do: :idle, else: socket.assigns.status

    assign(socket, plan: nil, changed: true, status: status)
  end

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_value), do: nil

  # ── Rendering ──────────────────────────────────────────────────────────

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        points:
          [{"origin", gettext("Origin"), assigns.origin}] ++
            for(
              {via, n} <- Enum.with_index(assigns.vias, 1),
              do: {"via-#{n}", gettext("Via point %{n}", n: n), via}
            ) ++ [{"destination", gettext("Destination"), assigns.destination}],
        placed: Enum.reject([assigns.origin | assigns.vias] ++ [assigns.destination], &is_nil/1),
        max_vias: @max_vias
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {gettext("Plan a trip")}
        <:subtitle>
          {gettext(
            "Give where the trip starts and ends, the departure and your limits: the road, the towns along it with enough lodgings and the days are proposed for you. Nothing is saved until you confirm."
          )}
        </:subtitle>
      </.header>

      <section id="plan-route" class="space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Route")}</h2>
        <ol id="plan-points" class="space-y-4 border-l-2 ps-4">
          <li :for={{key, label, place} <- @points} id={"plan-point-#{key}"} class="space-y-2">
            <div class="flex flex-wrap items-center gap-2">
              <span class="font-medium">{label}:</span>
              <span class="flex-1" id={"plan-point-#{key}-name"}>
                {if place, do: place.name, else: gettext("not set yet")}
              </span>
              <button
                type="button"
                phx-click="edit_point"
                phx-value-point={key}
                aria-label={gettext("Set %{point}", point: label)}
                class="btn btn-ghost btn-sm"
              >
                {if place, do: gettext("Change"), else: gettext("Set")}
              </button>
              <button
                :if={String.starts_with?(key, "via-")}
                type="button"
                phx-click="remove_via"
                phx-value-point={key}
                aria-label={gettext("Remove %{name}", name: label)}
                class="btn btn-ghost btn-sm"
              >
                <.icon name="hero-trash" class="size-4" />
                {gettext("Remove")}
              </button>
            </div>
            <.point_form :if={@editing == key} key={key} form={@point_form} placed={@placed} />
          </li>
        </ol>
        <.point_form
          :if={@editing == "new-via"}
          key="new-via"
          form={@point_form}
          placed={@placed}
        />
        <button
          :if={@editing != "new-via" and length(@vias) < @max_vias}
          id="plan-add-via"
          type="button"
          phx-click="edit_point"
          phx-value-point="new-via"
          class="btn btn-ghost btn-sm"
        >
          + {gettext("Via point")}
        </button>
        <p class="max-w-prose text-sm text-muted">
          {gettext(
            "Via points steer the road, for example to keep it on dual carriageways; it goes through them in order. They are not nights."
          )}
        </p>
      </section>

      <.form
        for={@form}
        id="plan-form"
        phx-change="validate"
        phx-submit="plan"
        class="max-w-2xl space-y-2"
      >
        <h2 class="text-xl font-semibold">{gettext("Trip and limits")}</h2>
        <.input field={@form[:name]} label={gettext("Name")} required />
        <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
          <.input
            field={@form[:departure_date]}
            type="date"
            label={gettext("Departure date")}
            required
          />
          <.input field={@form[:departure_time]} type="time" label={gettext("Departure time")} />
          <.input
            field={@form[:time_zone]}
            type="time_zone"
            label={gettext("Time zone at the origin")}
            required
          />
        </div>
        <.inputs_for :let={limits} field={@form[:limits]}>
          <%!-- One hint for the row, so its three fields stay level. --%>
          <p id="plan-limits-hint" class="pt-2 text-sm text-muted">
            {gettext("Hours and minutes, such as 8:30")}
          </p>
          <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
            <.input
              field={limits[:max_drive_minutes]}
              type="duration"
              aria-describedby="plan-limits-hint"
              label={gettext("Most driving per day")}
              required
            />
            <.input
              field={limits[:break_minutes]}
              type="duration"
              aria-describedby="plan-limits-hint"
              label={gettext("Breaks per day")}
              required
            />
            <.input
              field={limits[:daylight_minutes]}
              type="duration"
              aria-describedby="plan-limits-hint"
              label={gettext("Daylight left on arrival")}
              required
            />
          </div>
          <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
            <.input
              field={limits[:start]}
              type="select"
              label={gettext("Driving starts")}
              options={SplitPlanner.start_options()}
            />
            <.input
              field={limits[:start_time]}
              type="time"
              label={gettext("Start time (when it is a fixed time)")}
            />
          </div>
        </.inputs_for>
        <.input
          field={@form[:min_lodgings]}
          type="number"
          min="1"
          max="100"
          label={gettext("Fewest lodgings in a town")}
          hint={
            gettext(
              "Counted in OpenStreetMap within %{km} km of the town's centre: hotels, motels, guest houses, hostels and apartments. Towns are cities and towns within %{radius} km of the road, and villages too where no town fits a day.",
              km: Planner.lodging_radius_km(),
              radius: Planner.town_radius_km()
            )
          }
          required
        />
        <.error :if={@note == :points_missing}>
          {gettext("Place the origin and the destination first.")}
        </.error>
        <button id="plan-submit" class="btn btn-primary" disabled={@status == :working}>
          {gettext("Plan the trip")}
        </button>
      </.form>

      <p :if={@status == :working} id="plan-progress" role="status">
        <.icon name="hero-arrow-path" class="size-4 motion-safe:animate-spin" />
        {progress(@progress)}
      </p>
      <div :if={match?({:failed, _}, @status)} id="plan-failed" role="alert" class="space-y-2">
        <.status level={:red} icon={failure_icon(elem(@status, 1))}>
          {failure(elem(@status, 1))}
        </.status>
        <button
          :if={elem(@status, 1) != {:osrm, :no_route}}
          id="plan-retry"
          type="button"
          phx-click="retry"
          class="btn btn-sm"
        >
          {gettext("Try again")}
        </button>
      </div>

      <.proposal
        :if={@plan && (@status == :found or match?({:failed, {_, :villages}}, @status))}
        plan={@plan}
        found={@found}
        request={@request}
        forced={@forced}
        dropped={@dropped}
        map_trip={@map_trip}
        map_data={@map_data}
        map_view={@map_view}
        map_colour={@map_colour}
        note={@note}
      />
    </Layouts.app>
    """
  end

  attr :key, :string, required: true
  attr :form, :any, required: true
  attr :placed, :list, required: true

  # The point's search and map beside its form on a laptop, above it on a phone.
  defp point_form(assigns) do
    ~H"""
    <div class="grid gap-4 lg:grid-cols-2 lg:items-start">
      <.live_component
        module={StopPicker}
        id={"plan-picker-#{@key}"}
        form_id="plan-point-form"
        field={@form[:coordinates]}
        legs={[%Leg{stops: @placed}]}
      />
      <.form
        for={@form}
        id="plan-point-form"
        phx-change="change_point"
        phx-submit="save_point"
        class="space-y-2"
      >
        <.input field={@form[:name]} label={gettext("Place name")} required />
        <.input
          field={@form[:coordinates]}
          label={gettext("Coordinates (lat, lon)")}
          placeholder="-12.5, -45.25"
          required
        />
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
          <button type="button" phx-click="cancel_point" class="btn btn-ghost btn-sm">
            {gettext("Cancel")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr :plan, :map, required: true
  attr :found, :map, required: true
  attr :request, PlanRequest, required: true
  attr :forced, :any, required: true
  attr :dropped, :any, required: true
  attr :map_trip, :any, required: true
  attr :map_data, :string, required: true
  attr :map_view, :any, required: true
  attr :map_colour, :string, required: true
  attr :note, :any, required: true

  defp proposal(assigns) do
    %{plan: plan, found: found} = assigns
    candidates = MapSet.new(plan.candidates, & &1.id)

    assigns =
      assign(assigns,
        route: found.route,
        fastest: found.fastest,
        nights: night_days(plan),
        candidates: candidates,
        dual: dual_share(found.dual),
        notes:
          Map.new(plan.good, fn {position, share} ->
            {position, "#{good_text(share)} · #{dual_text(plan.dual[position])}"}
          end)
      )

    ~H"""
    <section id="plan-proposal" class="space-y-4">
      <h2 class="text-xl font-semibold">{gettext("Proposal")}</h2>
      <div id="plan-road" class="max-w-prose space-y-2">
        <p id="plan-road-figures">
          {gettext("The road: %{distance} · %{time} driving · %{good}",
            distance: Labels.distance(@route.metres / 1000),
            time: Labels.duration(@route.seconds),
            good: good_text(@route.share)
          )}
        </p>
        <p id="plan-road-dual">{dual_text(@dual)}</p>
        <p id="plan-road-choice">{choice(@route, @fastest, @found.offered)}</p>
        <p class="text-sm text-muted">
          {gettext(
            "Good roads are an estimate from OSRM's road classes (motorway, toll) and road numbers (federal BR-…, national N…), not a survey of their state."
          )}
          {gettext(
            "Dual carriageways are read from OpenStreetMap at a point of the road every %{km} km: a motorway, or a trunk road mapped as two one-way carriageways. They do not choose the road.",
            km: Planner.line_spacing_km()
          )}
        </p>
      </div>

      <TripMap.trip_map
        :if={match?({:ok, _}, @plan.split)}
        trip={@map_trip}
        data={@map_data}
        view={@map_view}
        places="[]"
        colour={@map_colour}
      />

      <h3 class="text-lg font-semibold">{gettext("Days")}</h3>
      <SplitPlanner.proposal
        split={@plan.split}
        trip={@plan.trip}
        limits={@request.limits}
        notes={@notes}
      />

      <%!-- Open or shut is the browser's: forcing a town keeps the list open. --%>
      <details id="plan-towns" phx-mounted={JS.ignore_attributes("open")}>
        <summary class="min-h-11 cursor-pointer py-2 font-medium">
          {gettext(
            "Towns along the road (%{count}): %{candidates} with at least %{min} lodgings or chosen by you",
            count: length(@found.towns),
            candidates: length(@plan.candidates),
            min: @request.min_lodgings
          )}
        </summary>
        <p :if={@found.towns == []} class="py-2">
          {gettext("OpenStreetMap has no city or town near this road.")}
        </p>
        <ol id="plan-town-list" class="divide-y">
          <li
            :for={town <- @found.towns}
            id={"plan-town-#{town.id}"}
            class="flex flex-wrap items-center gap-2 py-1"
          >
            <span class="flex-1">
              <span class="font-medium">{town.name}</span>
              <span :if={town.place == "village"}>({gettext("village")})</span>
              · {gettext("%{distance} from the start", distance: Labels.distance(town.metres / 1000))} · {ngettext(
                "%{count} lodging",
                "%{count} lodgings",
                town.lodgings
              )}
            </span>
            <.tag id={"plan-town-state-#{town.id}"}>
              {town_state(town, @nights, @candidates, @forced, @dropped)}
            </.tag>
            <button
              :if={town.id not in @forced}
              type="button"
              phx-click="force"
              phx-value-id={town.id}
              aria-label={gettext("Sleep in %{town}", town: town.name)}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Sleep here")}
            </button>
            <button
              :if={town.id in @candidates}
              type="button"
              phx-click="drop"
              phx-value-id={town.id}
              aria-label={gettext("Leave %{town} out", town: town.name)}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Leave out")}
            </button>
            <button
              :if={town.id in @forced or town.id in @dropped}
              type="button"
              phx-click="reset"
              phx-value-id={town.id}
              aria-label={gettext("Back to the rule for %{town}", town: town.name)}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Back to the rule")}
            </button>
          </li>
        </ol>
      </details>

      <div :if={match?({:ok, _}, @plan.split)} id="plan-save" class="max-w-prose space-y-2">
        <p>
          {gettext(
            "Saving creates the trip with these days, their legs and stops, and the origin, the nights and the destination as its overnight places. You can change all of it in the editor afterwards."
          )}
        </p>
        <button
          id="plan-save-button"
          type="button"
          phx-click="save"
          phx-disable-with={gettext("Saving…")}
          class="btn btn-primary"
        >
          {gettext("Save the trip")}
        </button>
      </div>
      <p :if={@note == :changed} id="plan-changed" role="alert">
        <.status level={:yellow}>
          {gettext(
            "The proposal changed while saving, so nothing was saved. Check it and save again."
          )}
        </.status>
      </p>
      <.error :if={match?({:refused, _}, @note)} id="plan-refused">
        {gettext("Not saved: %{reason}", reason: elem(@note, 1))}
      </.error>
    </section>
    """
  end

  # The day each night ends, by town id.
  defp night_days(%{split: {:ok, days}, candidates: candidates}) do
    for day <- days,
        town <- candidates,
        town.lat == day.to.lat and town.lon == day.to.lon,
        into: %{},
        do: {town.id, day.position}
  end

  defp night_days(_plan), do: %{}

  # ── Words ──────────────────────────────────────────────────────────────

  defp progress(nil), do: gettext("Starting…")
  defp progress(:route), do: gettext("Asking OSRM for the road…")

  defp progress({:towns, n, of}),
    do: gettext("Finding towns along the road in OpenStreetMap (%{n} of %{of})…", n: n, of: of)

  defp progress({:dual, n, of}),
    do:
      gettext(
        "Finding where the road runs on dual carriageways in OpenStreetMap (%{n} of %{of})…",
        n: n,
        of: of
      )

  defp progress({:villages, n, of}),
    do:
      gettext(
        "No town fits a day on part of the road: finding villages there in OpenStreetMap (%{n} of %{of})…",
        n: n,
        of: of
      )

  defp progress({:drives, n, of}),
    do:
      gettext("Asking OSRM for the drive from the road into each town (%{n} of %{of})…",
        n: n,
        of: of
      )

  defp progress({:lodgings, n, of}),
    do: gettext("Counting the towns' lodgings in OpenStreetMap (%{n} of %{of})…", n: n, of: of)

  defp failure({:osrm, :no_route}),
    do: gettext("OSRM found no road through these points. Move them onto a road and plan again.")

  defp failure({:osrm, :villages}),
    do:
      gettext(
        "The road service (OSRM) did not answer, so the drive into the villages where no town fits a day is not known. Nothing was saved; try again in a moment."
      )

  defp failure({:osrm, _}),
    do:
      gettext("The road service (OSRM) did not answer. Nothing was saved; try again in a moment.")

  defp failure({:overpass, :villages}),
    do:
      gettext(
        "OpenStreetMap's Overpass service did not answer, so the villages where no town fits a day are not known. Nothing was saved; try again in a moment."
      )

  defp failure({:overpass, :dual}),
    do:
      gettext(
        "OpenStreetMap's Overpass service did not answer, so how much of the road runs on dual carriageways is not known. Nothing was saved; try again in a moment."
      )

  defp failure({:overpass, _}),
    do:
      gettext(
        "OpenStreetMap's Overpass service did not answer, so the towns along the road are not known. Nothing was saved; try again in a moment."
      )

  defp failure(_stopped),
    do: gettext("Planning stopped before it finished. Nothing was saved; try again.")

  # A service that did not answer has its own icon (ADR 0014, #230).
  defp failure_icon({:osrm, :no_route}), do: nil
  defp failure_icon({service, _}) when service in [:osrm, :overpass], do: "hero-signal-slash-mini"
  defp failure_icon(_stopped), do: nil

  defp good_text(share),
    do:
      gettext("an estimated %{percent}% on motorways, toll roads or federal highways",
        percent: round(share * 100)
      )

  defp dual_text(share),
    do:
      gettext("%{percent}% on dual carriageways, from OpenStreetMap", percent: round(share * 100))

  # The road's share on dual carriageways: its last point measured is its end.
  defp dual_share(profile) do
    {metres, dual} = elem(profile, tuple_size(profile) - 1)
    if metres > 0, do: dual / metres, else: 0.0
  end

  defp choice(route, fastest, _offered) when route != fastest do
    gettext(
      "Chosen over the fastest road (%{time}, %{percent}% on such roads) for its better roads: %{more} longer, within the %{limit}% allowed.",
      time: Labels.duration(fastest.seconds),
      percent: round(fastest.share * 100),
      more: Labels.duration(route.seconds - fastest.seconds),
      limit: Planner.max_slower_percent()
    )
  end

  defp choice(_route, _fastest, 1), do: gettext("OSRM offered this road only.")

  defp choice(_route, _fastest, offered) do
    gettext(
      "OSRM offered %{count} roads: this is the fastest, and none of the others has better roads within %{limit}% more time.",
      count: offered,
      limit: Planner.max_slower_percent()
    )
  end

  defp town_state(town, nights, candidates, forced, dropped) do
    cond do
      nights[town.id] -> gettext("Night of day %{n}", n: nights[town.id])
      town.id in forced -> gettext("Chosen by you")
      town.id in dropped -> gettext("Left out by you")
      town.id in candidates -> gettext("Candidate")
      true -> gettext("Too few lodgings")
    end
  end
end
