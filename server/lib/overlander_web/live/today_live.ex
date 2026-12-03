defmodule OverlanderWeb.TodayLive do
  @moduledoc """
  The owner's "Today" page (#29): the current trip (`Trips.current_trip/1`)
  on today's date in the zone today's day starts in (`Dashboard.zone_at/2`).

    * What needs attention: open alerts, border days ahead whose documents
      are lacking, and "before departure" items still open.
    * Today's day: its driving hours, legs and stops (with directions), and
      where it sleeps.
    * The day's checklist (`Trips.daily_checklist/4`, ADR 0017): every day's
      items and a border day's, ticked per day; fuel, the power station and
      the phone tick themselves from the latest fresh reading, today only.
    * The days already done, each a link to its leg, stay and checklist.

  Before departure, or with no trip, it says so. Reloads every minute (a new
  day, readings ageing out) and works the checklist out again on each reading.
  """
  use OverlanderWeb, :live_view

  alias Overlander.{Alerts, Dashboard, Telemetry, Trips}
  alias Overlander.Trips.ChecklistItem
  alias OverlanderWeb.AlertLabels
  alias OverlanderWeb.TripLive.{Labels, Show, TripMap}

  @reload_every_ms 60_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Telemetry.subscribe()
      :timer.send_interval(@reload_every_ms, :reload)
    end

    {:ok, assign(socket, page_title: gettext("Today"), asked: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    asked =
      case Integer.parse(params["day"] || "") do
        {n, ""} -> n
        _ -> nil
      end

    {:noreply, socket |> assign(asked: asked) |> load()}
  end

  @impl true
  def handle_info(:reload, socket), do: {:noreply, load(socket)}

  # Only today's checklist reads readings, and only those of a source an item
  # measures that are newer than the one it has (a hub emptying its outbox
  # after a reconnect sends older ones).
  def handle_info({:reading, reading}, %{assigns: %{latest: %{} = latest}} = socket) do
    %{trip: trip, day: day} = socket.assigns

    measured =
      for %{measure: {source, _, _}} <- ChecklistItem.daily_templates(trip, day), do: source

    current = latest[reading.source]

    if reading.source in measured and
         (current == nil or DateTime.compare(reading.ts, current.ts) == :gt) do
      {:noreply,
       socket |> assign(latest: Map.put(latest, reading.source, reading)) |> checklist()}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:reading, _reading}, socket), do: {:noreply, socket}

  @impl true
  def handle_event("tick", %{"label" => label, "done" => done}, socket) do
    %{current_scope: scope, trip: trip, day: day} = socket.assigns

    if day do
      # A label that is no longer on the day's list (another tab removed the
      # border mark) is refused; the reload shows the list as it is.
      _ = Trips.tick_daily_item(scope, trip, day, label, done == "true")
    end

    {:noreply, load(socket)}
  end

  defp load(socket) do
    now = DateTime.utc_now()
    trip = Trips.current_trip(socket.assigns.current_scope)

    socket
    |> assign(trip: trip)
    |> assign(days(trip, now, socket.assigns.asked))
    |> assign(warnings(socket.assigns.current_scope, trip, now))
    |> checklist()
  end

  # Today's position (in progress only), the day shown (today's, or an
  # earlier one asked for) and the days already done.
  defp days(%{state: "in_progress", departure_date: %Date{} = departure} = trip, now, asked) do
    today = now |> DateTime.shift_zone!(Dashboard.zone_at(trip, now)) |> DateTime.to_date()
    position = Date.diff(today, departure) + 1
    done = Enum.filter(trip.days, &(&1.position < position))
    past = asked && Enum.find(done, &(&1.position == asked))
    day = past || Enum.find(trip.days, &(&1.position == position))

    %{
      position: position,
      day: day,
      today?: past == nil,
      done: done,
      latest: if(day && past == nil, do: Telemetry.latest_by_source())
    }
  end

  defp days(_trip, _now, _asked),
    do: %{position: nil, day: nil, today?: true, done: [], latest: nil}

  defp warnings(_scope, nil, _now), do: %{alerts: [], gaps: [], open_before: 0}

  defp warnings(scope, trip, now) do
    before = Trips.checklist(trip, now)

    %{
      alerts: Alerts.list_open(scope),
      gaps:
        for(
          {%{id: id}, position, gaps} <- Trips.document_gaps(scope, now),
          id == trip.id,
          do: {position, gaps}
        ),
      open_before: before.total - before.done
    }
  end

  defp checklist(%{assigns: %{day: nil}} = socket), do: assign(socket, checklist: nil)

  defp checklist(%{assigns: assigns} = socket) do
    assign(socket,
      checklist:
        Trips.daily_checklist(assigns.trip, assigns.day, assigns.latest, DateTime.utc_now())
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {gettext("Today")}
        <:subtitle :if={@trip}>
          <.link navigate={~p"/trips/#{@trip.id}"} class="link">{@trip.name}</.link>
          <span :if={@day}>
            · {Labels.day_heading(@trip, @day.position)}<span :if={@day.title}> · {@day.title}</span>
          </span>
        </:subtitle>
      </.header>

      <p :if={!@trip} id="today-none" class="space-x-1">
        <span>{gettext("No trip in progress or planned.")}</span>
        <.link navigate={~p"/trips"} class="link">{gettext("Trips")}</.link>
      </p>

      <p :if={@trip && @trip.state == "planned"} id="today-before-departure">
        {gettext("The trip has not started yet.")} {Labels.departure(@trip)}
      </p>

      <p :if={@trip && @trip.state == "in_progress" && !@day} id="today-off-plan">
        {off_plan(@trip, @position)}
      </p>

      <p :if={!@today?} id="today-past">
        <.link patch={~p"/today"} class="link inline-flex min-h-11 items-center">
          {gettext("Back to today")}
        </.link>
      </p>

      <.warnings
        :if={@trip && @today?}
        trip={@trip}
        alerts={@alerts}
        gaps={@gaps}
        open_before={@open_before}
      />

      <.day_plan :if={@day} trip={@trip} day={@day} />

      <section :if={@checklist} id="today-checklist" class="space-y-2">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="flex-1 text-lg font-semibold">{gettext("Checklist")}</h2>
          <span id="today-checklist-progress" class="text-sm font-medium">
            {gettext("%{done} of %{total} done", done: @checklist.done, total: @checklist.total)}
          </span>
        </div>
        <ul class="divide-y">
          <li
            :for={{item, i} <- Enum.with_index(@checklist.items)}
            id={"today-item-#{i}"}
            data-done={to_string(item.done)}
            class="flex flex-wrap items-center gap-2 py-2 text-sm"
          >
            <%!-- A reading that meets the item ticks it; then only the reading unticks it. --%>
            <label class="flex min-h-11 min-w-11 flex-1 cursor-pointer items-center gap-2">
              <input
                type="checkbox"
                checked={item.done}
                disabled={match?({:met, _}, item.measure)}
                phx-click="tick"
                phx-value-label={item.label}
                phx-value-done={to_string(!item.ticked)}
                class="checkbox checkbox-sm"
              />
              <span class={["font-medium", item.done && "text-base-content/70 line-through"]}>
                {Gettext.gettext(OverlanderWeb.Gettext, item.label)}
              </span>
            </label>
            <span class="badge badge-sm">{Gettext.gettext(OverlanderWeb.Gettext, item.category)}</span>
            <span :if={item.measure} class="basis-full">
              <.measure measure={item.measure} />
            </span>
          </li>
        </ul>
      </section>

      <section :if={@done != []} id="today-history" class="space-y-1">
        <h2 class="text-lg font-semibold">{gettext("Days done")}</h2>
        <ul class="flex flex-wrap gap-x-4">
          <li :for={day <- Enum.reverse(@done)}>
            <.link
              patch={~p"/today?day=#{day.position}"}
              aria-current={if(@day && @day.id == day.id, do: "page")}
              class="link inline-flex min-h-11 items-center"
            >
              {Labels.day_heading(@trip, day.position)}
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :trip, :any, required: true
  attr :alerts, :list, required: true
  attr :gaps, :list, required: true
  attr :open_before, :integer, required: true

  defp warnings(assigns) do
    ~H"""
    <section id="today-warnings" class="space-y-2">
      <h2 class="text-lg font-semibold">{gettext("Needs attention")}</h2>
      <p :if={@alerts == [] and @gaps == [] and @open_before == 0}>
        <.status level={:green}>{gettext("Nothing needs attention")}</.status>
      </p>
      <ul :if={@alerts != [] or @gaps != [] or @open_before > 0} class="space-y-2 text-sm">
        <li :for={alert <- @alerts} id={"today-alert-#{alert.id}"}>
          <.link navigate={~p"/alerts"} class="inline-flex min-h-11 items-center gap-2">
            <.status level={if(alert.severity == "critical", do: :red, else: :yellow)}>
              {AlertLabels.severity(alert.severity)}
            </.status>
            <span class="link">{AlertLabels.rule_name(alert.rule.key)}</span>
          </.link>
        </li>
        <li :for={{position, gaps} <- @gaps} id={"today-gaps-#{position}"} class="space-y-1">
          <.status level={:yellow}>{gettext("Documents for a border day")}</.status>
          <.link
            navigate={~p"/trips/#{@trip.id}"}
            class="link inline-flex min-h-11 items-center"
          >{Labels.day_heading(@trip, position)}</.link>{": " <>
            Enum.map_join(gaps, "; ", &Labels.gap/1)}
        </li>
        <li :if={@open_before > 0} id="today-before-open">
          <.link
            navigate={~p"/trips/#{@trip.id}" <> "#before-departure"}
            class="inline-flex min-h-11 items-center gap-2"
          >
            <.status level={:yellow}>{gettext("Before departure")}</.status>
            <span class="link">
              {ngettext("%{count} item still open", "%{count} items still open", @open_before)}
            </span>
          </.link>
        </li>
      </ul>
    </section>
    """
  end

  attr :trip, :any, required: true
  attr :day, :any, required: true

  defp day_plan(assigns) do
    assigns = assign(assigns, :stay, TripMap.stay_day(assigns.trip, assigns.day))

    ~H"""
    <section id="today-day" class="space-y-2">
      <h2 class="text-lg font-semibold">{gettext("The day")}</h2>
      <p :if={@day.is_border_day}>
        <.status level={:yellow}>{gettext("Border day")}</.status>
      </p>
      <p :if={Labels.driving(@trip, @day)}>{Labels.driving(@trip, @day)}</p>
      <p :if={@day.legs == []}>{gettext("No legs: a day without driving.")}</p>
      <ol :if={@day.legs != []} class="space-y-2">
        <li :for={leg <- @day.legs} id={"today-leg-#{leg.id}"} class="text-sm">
          <p class="font-medium">{leg.name}</p>
          <ol class="list-decimal pl-5">
            <li :for={stop <- leg.stops}>{Labels.kind(stop.kind)}: {stop.name}</li>
          </ol>
          <Show.directions leg={leg} />
        </li>
      </ol>
      <div :if={@stay} id="today-lodging" class="text-sm space-y-1">
        <p class="font-medium">{gettext("Lodging")}: {@stay.lodging.name}</p>
        <p>{Labels.stay(@trip, @stay.position, @stay.lodging)}</p>
        <p class="flex flex-wrap items-center gap-x-3">
          <span :if={@stay.lodging.address}>{@stay.lodging.address}</span>
          <a
            :if={@stay.lodging.phone}
            href={Labels.tel_url(@stay.lodging.phone)}
            class="link inline-flex min-h-11 items-center"
          >
            {@stay.lodging.phone}
          </a>
          <a
            :if={@stay.lodging.booking_url}
            href={@stay.lodging.booking_url}
            target="_blank"
            rel="noopener noreferrer"
            class="link inline-flex min-h-11 items-center"
          >
            {gettext("booking")}
          </a>
        </p>
      </div>
      <p :if={!@stay} id="today-no-lodging" class="text-sm">
        {gettext("No lodging for this night.")}
      </p>
    </section>
    """
  end

  attr :measure, :any, required: true

  defp measure(%{measure: {met, value}} = assigns) do
    assigns = assign(assigns, level: if(met == :met, do: :green, else: :yellow), value: value)

    ~H"""
    <.status level={@level}>
      {gettext("Measured: %{value}", value: AlertLabels.number(@value / 1, "pct"))}
    </.status>
    """
  end

  defp measure(%{measure: :no_reading} = assigns) do
    ~H"""
    <.status level={:grey}>{gettext("No recent reading: tick it by hand")}</.status>
    """
  end

  defp measure(%{measure: :not_today} = assigns) do
    ~H"""
    <span class="text-base-content/70">{gettext("Ticks itself only on its own day")}</span>
    """
  end

  # Started by hand before a departure date was set.
  defp off_plan(trip, nil), do: Labels.departure(trip)

  defp off_plan(trip, position) when position < 1,
    do: gettext("Day 1 is on %{date}.", date: Labels.date(trip.departure_date))

  defp off_plan(trip, _position) do
    case List.last(trip.days) do
      nil ->
        gettext("The trip has no days yet.")

      last ->
        gettext("The trip's days are over: the last was %{day}.",
          day: Labels.day_heading(trip, last.position)
        )
    end
  end
end
