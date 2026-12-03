defmodule OverlanderWeb.TripLive.BorderWaits do
  @moduledoc """
  The trip page's border waits (#121, ADR 0024): how the expected wait at a
  border day is estimated, the nearest departures earlier and later whose
  border days are quieter (`Trips.BorderWait.suggestions/2`, never applied on
  their own), and the holiday calendar the estimate counts, kept by the owner:
  public holidays and school-holiday periods per country, and the date it was
  last checked. Each border day's own estimate is `day_wait/1`, on its card.

  A component like `StayCandidates`, so the calendar's forms and events stay
  out of `TripLive.Show`; after a change it sends the editor
  `{BorderWaits, :changed}`, which reads the trip again and passes it back.
  Every holiday is looked up within the trip.
  """
  use OverlanderWeb, :live_component

  alias Overlander.Trips
  alias Overlander.Trips.{BorderWait, Day, Holiday, Trip}
  alias OverlanderWeb.TripLive.Labels

  @impl true
  def mount(socket), do: {:ok, assign(socket, editing: nil, form: nil)}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    trip = socket.assigns.trip

    {:ok,
     assign(socket,
       checked_form: to_form(Trips.change_trip(trip), id: "holidays-checked"),
       suggestions: trip.state == "planned" && BorderWait.suggestions(trip, socket.assigns.today)
     )}
  end

  # ── Events ─────────────────────────────────────────────────────────────

  @impl true
  def handle_event("add", _, socket), do: {:noreply, open(socket, %Holiday{kind: "public"})}

  def handle_event("edit", %{"id" => id}, socket),
    do: with_holiday(socket, id, &{:noreply, open(socket, &1)})

  # A late submit after the form closed does nothing.
  def handle_event("save", _params, %{assigns: %{editing: nil}} = socket), do: {:noreply, socket}

  def handle_event("save", %{"holiday" => params}, socket) do
    %{scope: scope, trip: trip, editing: editing} = socket.assigns

    result =
      case editing do
        %Holiday{id: nil} ->
          Trips.add_holiday(scope, trip, params)

        %Holiday{id: id} ->
          # Read again, so one removed meanwhile (or another trip's) is not written.
          with %Holiday{} = holiday <- Trips.get_item(trip, :holiday, id),
               do: Trips.update_item(scope, holiday, params)
      end

    case result do
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, form: to_form(cs))}
      _ -> {:noreply, socket |> close() |> changed()}
    end
  end

  def handle_event("cancel", _, socket), do: {:noreply, close(socket)}

  def handle_event("remove", %{"id" => id}, socket) do
    with_holiday(socket, id, fn holiday ->
      {:ok, _} = Trips.delete_item(socket.assigns.scope, holiday)
      socket = if editing?(socket.assigns.editing, holiday), do: close(socket), else: socket
      {:noreply, changed(socket)}
    end)
  end

  def handle_event("checked", %{"trip" => %{"holidays_checked_on" => on}}, socket) do
    %{scope: scope, trip: trip} = socket.assigns

    case Trips.update_trip(scope, trip, %{"holidays_checked_on" => on}) do
      {:ok, _} ->
        {:noreply, changed(socket)}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, checked_form: to_form(cs, id: "holidays-checked"))}
    end
  end

  defp with_holiday(socket, id, fun) do
    case Trips.get_item(socket.assigns.trip, :holiday, to_int(id)) do
      nil -> {:noreply, changed(socket)}
      holiday -> fun.(holiday)
    end
  end

  defp open(socket, holiday),
    do: assign(socket, editing: holiday, form: to_form(Trips.change_holiday(holiday)))

  defp close(socket), do: assign(socket, editing: nil, form: nil)

  defp editing?(%Holiday{id: id}, %Holiday{id: id}), do: true
  defp editing?(_editing, _holiday), do: false

  defp changed(socket) do
    send(self(), {__MODULE__, :changed})
    socket
  end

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
    ~H"""
    <section id={@id} class="space-y-3 print:hidden">
      <h2 class="text-lg font-semibold">{gettext("Border waits")}</h2>

      <div id="border-wait-rule" class="max-w-prose space-y-1 text-sm">
        <h3 class="font-medium">{gettext("How this is estimated")}</h3>
        <p>
          {gettext(
            "A border day starts as a short wait. A Friday, Sunday or Monday, or the day before or after a public holiday in either country, makes it medium. A public holiday in either country, or a long weekend around one (three days off or more in a row), makes it long. School holidays in either country raise it one step."
          )}
        </p>
        <p class="text-base-content/70">
          {gettext(
            "Only the holidays in this calendar count, for the countries each border day names. It is an estimate, not a measured wait."
          )}
        </p>
      </div>

      <div id="border-wait-suggestions" class="max-w-prose space-y-2 text-sm">
        <h3 class="font-medium">{gettext("Quieter departures")}</h3>
        <%= cond do %>
          <% @trip.state != "planned" -> %>
            <p>{gettext("The trip has started: the departure no longer moves.")}</p>
          <% @trip.departure_date == nil -> %>
            <p>{gettext("Set the departure date to estimate the border waits.")}</p>
          <% @suggestions == nil -> %>
            <p>{gettext("No border days yet: mark a day as one to estimate its wait.")}</p>
          <% @suggestions.quiet -> %>
            <p id="border-wait-quiet">
              <.status level={:green}>
                {gettext("Every border day looks like a short wait on this departure.")}
              </.status>
            </p>
          <% true -> %>
            <.suggestion
              id="border-wait-earlier"
              suggestion={@suggestions.earlier}
              none={
                gettext(
                  "No earlier departure within %{days} days (and not before today) has quieter border days.",
                  days: BorderWait.search_days()
                )
              }
            />
            <.suggestion
              id="border-wait-later"
              suggestion={@suggestions.later}
              none={
                gettext("No later departure within %{days} days has quieter border days.",
                  days: BorderWait.search_days()
                )
              }
            />
            <p class="text-base-content/70">
              {gettext("Nothing changes until you edit the trip's departure.")}
            </p>
        <% end %>
      </div>

      <div id="holiday-calendar" class="space-y-2">
        <h3 class="font-medium">{gettext("Holiday calendar")}</h3>
        <p class="max-w-prose text-sm text-base-content/70">
          {gettext(
            "Public holidays and school holidays of the countries the border days name, as you check them. Nothing is looked up elsewhere."
          )}
        </p>
        <.form
          for={@checked_form}
          id="holidays-checked-form"
          phx-submit="checked"
          phx-target={@myself}
          class="flex flex-wrap items-end gap-2"
        >
          <.input
            field={@checked_form[:holidays_checked_on]}
            type="date"
            label={gettext("Calendar checked on")}
          />
          <button class="btn btn-sm mb-2">{gettext("Save")}</button>
        </.form>
        <p :if={@trip.holidays == []} id="holidays-none" class="text-sm text-base-content/70">
          {gettext("No holidays yet.")}
        </p>
        <ul id="holiday-list" class="divide-y text-sm">
          <li :for={holiday <- @trip.holidays} id={"holiday-#{holiday.id}"} class="space-y-2 py-2">
            <div class="flex flex-wrap items-center gap-2">
              <span class="flex-1">
                {Enum.join(
                  [
                    holiday.country,
                    Labels.holiday_kind(holiday.kind),
                    holiday.name,
                    Labels.holiday_dates(holiday)
                  ],
                  " · "
                )}
              </span>
              <div class="flex items-center gap-1 max-sm:w-full">
                <button
                  phx-click="edit"
                  phx-value-id={holiday.id}
                  phx-target={@myself}
                  aria-label={gettext("Edit %{item}", item: holiday.name)}
                  class="btn btn-ghost btn-sm"
                >
                  {gettext("Edit")}
                </button>
                <button
                  phx-click="remove"
                  phx-value-id={holiday.id}
                  phx-target={@myself}
                  data-confirm={gettext("Remove %{name}?", name: holiday.name)}
                  aria-label={gettext("Remove %{name}", name: holiday.name)}
                  class="btn btn-ghost btn-sm text-error ms-auto sm:ms-6"
                >
                  <.icon name="hero-trash" class="size-4" />
                  {gettext("Remove")}
                </button>
              </div>
            </div>
            <.holiday_form
              :if={editing?(@editing, holiday)}
              id={"edit-holiday-#{holiday.id}"}
              form={@form}
              myself={@myself}
            />
          </li>
        </ul>
        <.holiday_form
          :if={match?(%Holiday{id: nil}, @editing)}
          id="add-holiday"
          form={@form}
          myself={@myself}
        />
        <button
          :if={!match?(%Holiday{id: nil}, @editing)}
          id="show-add-holiday"
          phx-click="add"
          phx-target={@myself}
          class="btn btn-ghost btn-sm"
        >
          + {gettext("Holiday")}
        </button>
      </div>

      <%!-- Suggestions for the calendar's and the border days' country fields,
        so a country is typed the same way in both. --%>
      <datalist id="holiday-countries">
        <option :for={country <- countries(@trip)} value={country} />
      </datalist>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :suggestion, :map, default: nil
  attr :none, :string, required: true

  defp suggestion(%{suggestion: nil} = assigns), do: ~H|<p id={@id}>{@none}</p>|

  defp suggestion(assigns) do
    ~H"""
    <div id={@id} class="space-y-1">
      <p class="font-medium">{shifted(@suggestion)}</p>
      <ul class="space-y-1">
        <li
          :for={move <- @suggestion.days}
          id={"#{@id}-day-#{move.position}"}
          class="flex flex-wrap items-center gap-1"
        >
          <span>{gettext("Day %{n}", n: move.position)}:</span>
          <%!-- Each side keeps its date and wait together when the line wraps. --%>
          <span class="inline-flex items-center gap-1">
            {Labels.weekday_date(move.from)}
            <.status level={Labels.wait_level(move.from_level)}>
              {Labels.wait(move.from_level)}
            </.status>
          </span>
          <span class="inline-flex items-center gap-1">
            <span aria-hidden="true">→</span>
            <span class="sr-only">{gettext("becomes")}</span>
            {Labels.weekday_date(move.to)}
            <.status level={Labels.wait_level(move.to_level)}>{Labels.wait(move.to_level)}</.status>
          </span>
        </li>
      </ul>
    </div>
    """
  end

  defp shifted(%{shift: shift, departure: date}) when shift < 0,
    do:
      ngettext(
        "%{count} day earlier: departure %{date}",
        "%{count} days earlier: departure %{date}",
        -shift,
        date: Labels.weekday_date(date, gettext("%d/%m/%Y"))
      )

  defp shifted(%{shift: shift, departure: date}),
    do:
      ngettext(
        "%{count} day later: departure %{date}",
        "%{count} days later: departure %{date}",
        shift,
        date: Labels.weekday_date(date, gettext("%d/%m/%Y"))
      )

  attr :id, :string, required: true
  attr :form, :map, required: true
  attr :myself, :any, required: true

  defp holiday_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id={@id}
      phx-submit="save"
      phx-target={@myself}
      class="max-w-2xl space-y-2"
    >
      <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <.input
          field={@form[:country]}
          label={gettext("Country")}
          list="holiday-countries"
          required
        />
        <.input
          field={@form[:kind]}
          type="select"
          label={gettext("Type")}
          options={Labels.holiday_kind_options()}
        />
      </div>
      <.input field={@form[:name]} label={gettext("Name")} required />
      <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <.input field={@form[:starts_on]} type="date" label={gettext("From")} required />
        <.input field={@form[:ends_on]} type="date" label={gettext("To (blank: one day)")} />
      </div>
      <div class="flex gap-2">
        <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
        <button type="button" phx-click="cancel" phx-target={@myself} class="btn btn-ghost btn-sm">
          {gettext("Cancel")}
        </button>
      </div>
    </.form>
    """
  end

  defp countries(%Trip{holidays: holidays, days: days}) do
    Enum.uniq(Enum.map(holidays, & &1.country) ++ Enum.flat_map(days, &BorderWait.countries/1))
  end

  # ── A border day's estimate, on its card ───────────────────────────────

  attr :trip, Trip, required: true
  attr :day, Day, required: true

  attr :wait, :map,
    default: nil,
    doc: "the day's entry of `BorderWait.days/1`, nil without a date"

  def day_wait(assigns) do
    countries = BorderWait.countries(assigns.day)
    # Matched as typed: a country the calendar does not know counts no holidays.
    known = MapSet.new(assigns.trip.holidays, & &1.country)

    assigns =
      assign(assigns,
        countries: countries,
        unknown: Enum.reject(countries, &MapSet.member?(known, &1))
      )

    ~H"""
    <div id={"border-wait-#{@day.id}"} class="rounded-box bg-base-200 p-3 text-sm space-y-1">
      <div class="flex flex-wrap items-center gap-2">
        <span class="badge badge-sm">{gettext("Expected wait at the border")}</span>
        <span :if={@wait} id={"border-wait-level-#{@day.id}"} data-level={@wait.level}>
          <.status level={Labels.wait_level(@wait.level)}>{Labels.wait(@wait.level)}</.status>
        </span>
        <span :if={@countries != []}>{Enum.join(@countries, " → ")}</span>
      </div>
      <p :if={!@wait}>{gettext("Set the departure date to estimate the border waits.")}</p>
      <p :if={@countries == []} id={"border-wait-no-countries-#{@day.id}"}>
        {gettext(
          "Name the countries this day leaves and enters (Edit) to count their holidays; until then only the weekday counts."
        )}
      </p>
      <p :if={@unknown != []} id={"border-wait-unknown-#{@day.id}"}>
        {gettext(
          "The holiday calendar has nothing for %{countries}: check the name is typed as in the calendar.",
          countries: Enum.join(@unknown, ", ")
        )}
      </p>
      <ul
        :if={@wait && @wait.reasons != []}
        id={"border-wait-reasons-#{@day.id}"}
        class="list-disc pl-5"
      >
        <li :for={reason <- @wait.reasons}>{Labels.wait_reason(reason)}</li>
      </ul>
      <p :if={@wait && @wait.reasons == []}>
        {gettext("No busy weekday or holiday on this date.")}
      </p>
      <p :if={@wait} class="text-base-content/70">
        {Labels.wait_as_of(@trip)} ·
        <a href="#border-waits" class="link inline-flex min-h-11 items-center">
          {gettext("How this is estimated")}
        </a>
      </p>
    </div>
    """
  end
end
