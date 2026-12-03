defmodule OverlanderWeb.TripLive.StayCandidates do
  @moduledoc """
  The trip page's candidate stays (#120): for each day, the places compared
  for the stay that starts on it, favourites first, with the figures the
  owner weighs and when they were checked. "Favourites only" leaves the
  favourites, still grouped by day. Picking one makes it the day's stay
  (`Overlander.Trips.pick_stay_candidate/2`), and a refusal (a night shared
  with another stay) shows on the candidate. A link to a Booking.com or Airbnb
  listing opens with that stay's dates (`Labels.booking_url/3`); each nearby
  supermarket has walking directions (`Labels.walking_url/2`).

  A component, so its form, the "favourites only" switch and a refused pick
  live here and its events stay out of `TripLive.Show`; after a change it
  sends the editor `{StayCandidates, :changed}`, which reads the trip again and
  passes it back. Every record is looked up within the trip, so an id of
  another trip's day or candidate changes nothing.
  """
  use OverlanderWeb, :live_component

  alias Overlander.Trips
  alias Overlander.Trips.{Day, StayCandidate, Trip}
  alias OverlanderWeb.TripLive.{Labels, StopPicker}

  @impl true
  def update(assigns, socket) do
    # A refusal says why a pick failed on the trip as it was.
    refused = if assigns.trip == socket.assigns[:trip], do: socket.assigns.refused
    {:ok, socket |> assign(assigns) |> assign(refused: refused)}
  end

  @impl true
  def mount(socket),
    do: {:ok, assign(socket, editing: nil, form: nil, favourites_only: false, refused: nil)}

  # ── Events ─────────────────────────────────────────────────────────────

  @impl true
  def handle_event("add", %{"day" => day_id}, socket) do
    case Trips.get_item(socket.assigns.trip, :day, to_int(day_id)) do
      nil ->
        {:noreply, changed(socket)}

      %Day{id: id} ->
        # The day's stay as the default length, so picking keeps it.
        lodging = Enum.find_value(socket.assigns.trip.days, &(&1.id == id && &1.lodging))

        {:noreply,
         open(socket, %StayCandidate{day_id: id, nights: (lodging && lodging.nights) || 1})}
    end
  end

  def handle_event("edit", %{"id" => id}, socket),
    do: with_candidate(socket, id, &{:noreply, open(socket, &1)})

  def handle_event("change", %{"stay_candidate" => params}, socket) do
    case socket.assigns.editing do
      nil ->
        {:noreply, socket}

      candidate ->
        form = candidate |> Trips.change_stay_candidate(params) |> Map.put(:action, :validate)
        {:noreply, assign(socket, form: to_form(form))}
    end
  end

  # A late submit after the form closed does nothing.
  def handle_event("save", _params, %{assigns: %{editing: nil}} = socket), do: {:noreply, socket}

  def handle_event("save", %{"stay_candidate" => params}, socket) do
    %{scope: scope, trip: trip, editing: editing} = socket.assigns

    # Read again, so a day or candidate removed meanwhile (or of another trip) is not written.
    result =
      case editing do
        %StayCandidate{id: nil, day_id: day_id} ->
          with %Day{} = day <- Trips.get_item(trip, :day, day_id),
               do: Trips.add_stay_candidate(scope, day, params)

        %StayCandidate{id: id} ->
          with %StayCandidate{} = candidate <- Trips.get_item(trip, :stay_candidate, id),
               do: Trips.update_item(scope, candidate, params)
      end

    case result do
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, form: to_form(cs))}
      _ -> {:noreply, socket |> close() |> changed()}
    end
  end

  def handle_event("cancel", _, socket), do: {:noreply, close(socket)}

  def handle_event("favourite", %{"id" => id} = params, socket) do
    with_candidate(socket, id, fn candidate ->
      on = params["on"] == "true"
      {:ok, _} = Trips.update_item(socket.assigns.scope, candidate, %{favourite: on})
      {:noreply, changed(socket)}
    end)
  end

  def handle_event("pick", %{"id" => id}, socket) do
    with_candidate(socket, id, fn candidate ->
      case Trips.pick_stay_candidate(socket.assigns.scope, candidate) do
        {:ok, _} ->
          {:noreply, socket |> assign(refused: nil) |> changed()}

        {:error, %Ecto.Changeset{} = cs} ->
          {:noreply, assign(socket, refused: {candidate.id, reasons(cs)})}

        # Its day was removed meanwhile.
        {:error, :not_found} ->
          {:noreply, changed(socket)}
      end
    end)
  end

  def handle_event("remove", %{"id" => id}, socket) do
    with_candidate(socket, id, fn candidate ->
      {:ok, _} = Trips.delete_item(socket.assigns.scope, candidate)

      socket = if editing?(socket.assigns.editing, candidate), do: close(socket), else: socket

      {:noreply, changed(socket)}
    end)
  end

  def handle_event("favourites_only", _, socket),
    do: {:noreply, assign(socket, favourites_only: !socket.assigns.favourites_only)}

  defp with_candidate(socket, id, fun) do
    case Trips.get_item(socket.assigns.trip, :stay_candidate, to_int(id)) do
      nil -> {:noreply, changed(socket)}
      candidate -> fun.(candidate)
    end
  end

  defp reasons(%Ecto.Changeset{errors: errors}),
    do: Enum.map_join(errors, "; ", fn {_field, error} -> translate_error(error) end)

  defp open(socket, candidate) do
    assign(socket,
      editing: candidate,
      form: to_form(Trips.change_stay_candidate(candidate)),
      refused: nil
    )
  end

  defp close(socket), do: assign(socket, editing: nil, form: nil)

  # The editor reads the trip again (the day's stay may have changed too).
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
    assigns = assign(assigns, :days, shown_days(assigns.trip, assigns.favourites_only))

    ~H"""
    <section id={@id} class="space-y-2 print:hidden">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="flex-1 text-lg font-semibold">{gettext("Candidate stays")}</h2>
        <button
          :if={@trip.days != []}
          id="candidates-favourites-only"
          phx-click="favourites_only"
          phx-target={@myself}
          aria-pressed={to_string(@favourites_only)}
          class="btn btn-ghost btn-sm"
        >
          <.icon name={if @favourites_only, do: "hero-star-solid", else: "hero-star"} class="size-4" />
          {gettext("Favourites only")}
        </button>
      </div>
      <p :if={@trip.days == []} class="max-w-prose text-sm text-base-content/70">
        {gettext("Add a day first: candidates are compared for the stay that starts on a day.")}
      </p>
      <p
        :if={@favourites_only and @days == []}
        id="candidates-no-favourites"
        class="max-w-prose text-sm text-base-content/70"
      >
        {gettext("No favourites yet: mark the candidates you prefer with the star.")}
      </p>
      <ol id="candidate-days" class="divide-y">
        <li :for={day <- @days} id={"candidates-day-#{day.id}"} class="space-y-2 py-3">
          <div class="flex flex-wrap items-center gap-2">
            <h3 class="flex-1 font-medium">
              {Labels.day_heading(@trip, day.position)}
              <span id={"candidates-stay-#{day.id}"} class="block text-sm font-normal">
                {if day.lodging,
                  do: gettext("Stay: %{name}", name: day.lodging.name),
                  else: gettext("No stay chosen")}
              </span>
            </h3>
            <button
              :if={!@favourites_only and !adding?(@editing, day)}
              id={"show-add-candidate-#{day.id}"}
              phx-click="add"
              phx-value-day={day.id}
              phx-target={@myself}
              class="btn btn-ghost btn-sm"
            >
              + {gettext("Candidate")}
            </button>
          </div>
          <ul :if={candidates(day, @favourites_only) != []} class="space-y-4 border-l-2 ps-4">
            <li
              :for={candidate <- candidates(day, @favourites_only)}
              id={"candidate-#{candidate.id}"}
              class="space-y-1 text-sm"
            >
              <.candidate
                trip={@trip}
                day={day}
                candidate={candidate}
                refused={@refused}
                myself={@myself}
              />
              <.candidate_form
                :if={editing?(@editing, candidate)}
                form={@form}
                form_id={"edit-candidate-#{candidate.id}"}
                day={day}
                myself={@myself}
              />
            </li>
          </ul>
          <.candidate_form
            :if={adding?(@editing, day)}
            form={@form}
            form_id={"add-candidate-#{day.id}"}
            day={day}
            myself={@myself}
          />
        </li>
      </ol>
    </section>
    """
  end

  attr :trip, Trip, required: true
  attr :day, Day, required: true
  attr :candidate, StayCandidate, required: true
  attr :refused, :any, required: true
  attr :myself, :any, required: true

  defp candidate(assigns) do
    %{trip: trip, day: day, candidate: candidate} = assigns

    assigns =
      assign(assigns,
        chosen?: day.lodging != nil and day.lodging.stay_candidate_id == candidate.id,
        refusal: refusal(assigns.refused, candidate),
        figures: figures(candidate),
        link:
          candidate.booking_url &&
            Labels.booking_url(
              candidate.booking_url,
              Trip.day_date(trip, day.position),
              candidate.nights
            )
      )

    ~H"""
    <div class="flex flex-wrap items-center gap-2">
      <button
        id={"candidate-favourite-#{@candidate.id}"}
        phx-click="favourite"
        phx-value-id={@candidate.id}
        phx-value-on={to_string(!@candidate.favourite)}
        phx-target={@myself}
        aria-pressed={to_string(@candidate.favourite)}
        aria-label={gettext("Favourite: %{name}", name: @candidate.name)}
        class="btn btn-ghost btn-sm btn-square"
      >
        <.icon
          name={if @candidate.favourite, do: "hero-star-solid", else: "hero-star"}
          class={["size-5", @candidate.favourite && "text-warning"]}
        />
      </button>
      <span class="flex-1 font-medium">{@candidate.name}</span>
      <span :if={@chosen?} id={"candidate-chosen-#{@candidate.id}"}>
        <.status level={:green}>{gettext("Chosen stay")}</.status>
      </span>
      <a href={Labels.map_url(@candidate)} target="_blank" rel="noopener" class="btn btn-ghost btn-sm">
        {gettext("map")}
      </a>
    </div>
    <p id={"candidate-figures-#{@candidate.id}"}>{@figures}</p>
    <p
      :if={@candidate.address || @candidate.phone || @link}
      class="flex flex-wrap items-center gap-x-3"
    >
      <span :if={@candidate.address}>{@candidate.address}</span>
      <a
        :if={@candidate.phone}
        href={Labels.tel_url(@candidate.phone)}
        class="link inline-flex min-h-11 items-center"
      >
        {@candidate.phone}
      </a>
      <a
        :if={@link}
        id={"candidate-link-#{@candidate.id}"}
        href={elem(@link, 0)}
        target="_blank"
        rel="noopener noreferrer"
        class="link inline-flex min-h-11 items-center"
      >
        {link_text(@trip, @day, @candidate, @link)}
      </a>
    </p>
    <p :if={@candidate.pet_policy}>{gettext("Pets")}: {@candidate.pet_policy}</p>
    <p :if={@candidate.parking}>{gettext("Parking")}: {@candidate.parking}</p>
    <p :if={@candidate.notes} class="max-w-prose whitespace-pre-line">{@candidate.notes}</p>
    <ul
      :if={@candidate.supermarkets != []}
      id={"candidate-supermarkets-#{@candidate.id}"}
      class="space-y-1"
    >
      <li :for={market <- @candidate.supermarkets} class="flex flex-wrap items-center gap-x-3">
        <span>
          <.icon name="hero-shopping-cart" class="size-4" />
          {market.name}<span :if={market.walk_m}> · {gettext("%{metres} m on foot",
            metres: market.walk_m
          )}</span>
        </span>
        <a
          href={Labels.walking_url(@candidate, market)}
          target="_blank"
          rel="noopener"
          aria-label={gettext("Walking directions to %{name}", name: market.name)}
          class="link inline-flex min-h-11 items-center"
        >
          {gettext("Walking directions")}
        </a>
      </li>
    </ul>
    <p :if={@candidate.checked_on} class="text-xs text-base-content/70">
      {gettext("Figures checked on %{date}", date: Labels.date(@candidate.checked_on))}
    </p>
    <.error :if={@refusal} id={"candidate-refused-#{@candidate.id}"} role="alert">
      {gettext("Not chosen: %{reason}", reason: @refusal)}
    </.error>
    <%!-- On a phone the actions take their own line and Remove its far end,
      as elsewhere on the trip page. --%>
    <div id={"candidate-actions-#{@candidate.id}"} class="flex items-center gap-1 max-sm:w-full">
      <button
        id={"candidate-pick-#{@candidate.id}"}
        phx-click="pick"
        phx-value-id={@candidate.id}
        phx-target={@myself}
        data-confirm={
          @day.lodging && !@chosen? &&
            gettext(
              "Replace the stay %{current} with %{name}? Its check-in and check-out times are cleared.",
              current: @day.lodging.name,
              name: @candidate.name
            )
        }
        class="btn btn-sm"
      >
        {if @chosen?, do: gettext("Update the stay"), else: gettext("Choose this stay")}
      </button>
      <button
        phx-click="edit"
        phx-value-id={@candidate.id}
        phx-target={@myself}
        aria-label={gettext("Edit %{item}", item: @candidate.name)}
        class="btn btn-ghost btn-sm"
      >
        {gettext("Edit")}
      </button>
      <button
        phx-click="remove"
        phx-value-id={@candidate.id}
        phx-target={@myself}
        data-confirm={gettext("Remove %{name}?", name: @candidate.name)}
        aria-label={gettext("Remove %{name}", name: @candidate.name)}
        class="btn btn-ghost btn-sm text-error ms-auto sm:ms-6"
      >
        <.icon name="hero-trash" class="size-4" />
        {gettext("Remove")}
      </button>
    </div>
    """
  end

  attr :form, :any, required: true
  attr :form_id, :string, required: true
  attr :day, Day, required: true
  attr :myself, :any, required: true

  # A place's search and map beside its form on a laptop, above it on a phone,
  # as for the editor's stops and lodgings.
  defp candidate_form(assigns) do
    # Up to 5 (`StayCandidate.changeset/2`): the button goes at the fifth.
    assigns =
      assign(
        assigns,
        :markets,
        length(Ecto.Changeset.get_field(assigns.form.source, :supermarkets))
      )

    ~H"""
    <div class="grid gap-4 lg:grid-cols-2 lg:items-start">
      <.live_component
        module={StopPicker}
        id={"picker-#{@form_id}"}
        form_id={@form_id}
        field={@form[:coordinates]}
        legs={@day.legs}
      />
      <.form
        for={@form}
        id={@form_id}
        phx-change="change"
        phx-submit="save"
        phx-target={@myself}
        class="space-y-2"
      >
        <.input field={@form[:name]} label={gettext("Name")} required />
        <.input
          field={@form[:coordinates]}
          label={gettext("Coordinates (lat, lon)")}
          placeholder="-12.5, -45.25"
          required
        />
        <.input
          field={@form[:booking_url]}
          type="url"
          label={gettext("Link")}
          placeholder="https://"
        />
        <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
          <.input
            field={@form[:nights]}
            type="number"
            min="1"
            max="365"
            label={gettext("Nights")}
            required
          />
          <.input
            field={@form[:price_per_night]}
            type="number"
            min="0"
            step="0.01"
            label={gettext("Price per night")}
          />
          <.input
            field={@form[:currency]}
            label={gettext("Currency")}
            placeholder="BRL"
            maxlength="3"
          />
          <.input
            field={@form[:rating]}
            type="number"
            min="0"
            max="10"
            step="0.1"
            label={gettext("Rating")}
          />
          <.input field={@form[:reviews]} type="number" min="0" label={gettext("Reviews")} />
          <.input field={@form[:checked_on]} type="date" label={gettext("Figures checked on")} />
        </div>
        <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
          <.input field={@form[:address]} label={gettext("Address")} />
          <.input field={@form[:phone]} type="tel" label={gettext("Telephone")} />
          <.input field={@form[:pet_policy]} label={gettext("Pets (policy and limits)")} />
          <.input field={@form[:parking]} label={gettext("Parking")} />
          <.input
            field={@form[:centre_km]}
            type="number"
            min="0"
            step="0.1"
            label={gettext("Distance from the town centre (km)")}
          />
          <.input
            field={@form[:air_conditioning]}
            type="checkbox"
            label={gettext("Air conditioning")}
          />
        </div>
        <.input field={@form[:notes]} type="textarea" label={gettext("Notes")} />
        <fieldset class="space-y-2">
          <legend class="text-sm font-medium">{gettext("Supermarkets nearby")}</legend>
          <.inputs_for :let={market} field={@form[:supermarkets]}>
            <div class="grid grid-cols-1 items-end gap-2 border-l-2 ps-3 sm:grid-cols-[1fr_1fr_8rem_auto]">
              <input type="hidden" name="stay_candidate[supermarkets_sort][]" value={market.index} />
              <.input field={market[:name]} label={gettext("Supermarket")} required />
              <.input
                field={market[:coordinates]}
                label={gettext("Coordinates (lat, lon)")}
                placeholder="-12.5, -45.25"
                required
              />
              <.input
                field={market[:walk_m]}
                type="number"
                min="0"
                label={gettext("On foot (m)")}
              />
              <button
                type="button"
                name="stay_candidate[supermarkets_drop][]"
                value={market.index}
                phx-click={JS.dispatch("change")}
                aria-label={gettext("Remove supermarket %{n}", n: market.index + 1)}
                class="btn btn-ghost btn-sm text-error mb-2"
              >
                <.icon name="hero-trash" class="size-4" />
                {gettext("Remove")}
              </button>
            </div>
          </.inputs_for>
          <.error :for={msg <- translate_errors(@form.errors, :supermarkets)}>{msg}</.error>
          <input type="hidden" name="stay_candidate[supermarkets_drop][]" />
          <button
            :if={@markets < 5}
            type="button"
            id={"#{@form_id}-add-supermarket"}
            name="stay_candidate[supermarkets_sort][]"
            value="new"
            phx-click={JS.dispatch("change")}
            class="btn btn-ghost btn-sm"
          >
            + {gettext("Supermarket")}
          </button>
        </fieldset>
        <div class="flex gap-2">
          <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
          <button type="button" phx-click="cancel" phx-target={@myself} class="btn btn-ghost btn-sm">
            {gettext("Cancel")}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  # With "favourites only", the days that have one, and only those.
  defp shown_days(%Trip{days: days}, false), do: days

  defp shown_days(%Trip{days: days}, true),
    do: Enum.filter(days, fn day -> Enum.any?(day.stay_candidates, & &1.favourite) end)

  defp candidates(%Day{stay_candidates: candidates}, false), do: candidates

  defp candidates(%Day{stay_candidates: candidates}, true),
    do: Enum.filter(candidates, & &1.favourite)

  defp editing?(%StayCandidate{id: id}, %StayCandidate{id: id}) when id != nil, do: true
  defp editing?(_editing, _candidate), do: false

  defp refusal({id, reason}, %StayCandidate{id: id}), do: reason
  defp refusal(_refused, _candidate), do: nil

  defp adding?(%StayCandidate{id: nil, day_id: day_id}, %Day{id: day_id}), do: true
  defp adding?(_editing, _day), do: false

  # "2 nights · rated 8.7 (120 reviews) · 250.00 BRL per night · 1.2 km from the centre · air conditioning"
  defp figures(%StayCandidate{} = c) do
    [
      ngettext("%{count} night", "%{count} nights", c.nights),
      rating(c.rating, c.reviews),
      c.price_per_night &&
        gettext("%{price} per night",
          price:
            Enum.join(
              Enum.reject([Decimal.to_string(c.price_per_night, :normal), c.currency], &is_nil/1),
              " "
            )
        ),
      c.centre_km && gettext("%{km} km from the centre", km: number(c.centre_km)),
      c.air_conditioning && gettext("air conditioning")
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp rating(nil, nil), do: nil
  defp rating(nil, reviews), do: ngettext("%{count} review", "%{count} reviews", reviews)
  defp rating(rating, nil), do: gettext("rated %{rating}", rating: number(rating))

  defp rating(rating, reviews),
    do:
      ngettext(
        "rated %{rating} (%{count} review)",
        "rated %{rating} (%{count} reviews)",
        reviews,
        rating: number(rating)
      )

  defp number(value), do: :erlang.float_to_binary(value / 1, [{:decimals, 2}, :compact])

  defp link_text(trip, day, candidate, {_url, true}) do
    check_in = Trip.day_date(trip, day.position)

    gettext("Open the link with %{check_in} to %{check_out}",
      check_in: Labels.date(check_in),
      check_out: Labels.date(Date.add(check_in, candidate.nights))
    )
  end

  defp link_text(_trip, _day, _candidate, {_url, false}), do: gettext("Open the link")
end
