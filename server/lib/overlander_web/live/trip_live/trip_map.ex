defmodule OverlanderWeb.TripLive.TripMap do
  @moduledoc """
  The whole trip on one map, day by day (#114), above the trip editor's days.
  Each leg follows the road once it is known (`Leg.road/1`), else joins its
  stops; straight lines join one leg to the next, the last stop to where the
  day sleeps and the night before to the day's first place, so the days follow
  each other. A day sleeps at its stay, or at an earlier day's stay of more
  than one night. A stay is a square numbered by the days that sleep there
  ("2–3"); a day with no stay ends in a numbered circle at its last stop.
  Border crossings (stops of the border type) are diamonds. Neighbouring days
  alternate colour and solid or dashed lines, and the legend says all of it in
  words.

  Picking a day (its card's button, the day on the map, or the "Show on the
  map" list) zooms the map to it; the list also zooms to a part of the trip
  between border days (`view/2`). The `TripMap` hook draws the map and brings
  the card of a day picked on it into view. A day with neither a stop nor a
  stay, or a leg without stops, is listed under the map as not on it.

  The owner turns on layers of places stored on the trip (`layers/1`,
  `places/2`): its placed contacts, one layer per kind, and the supermarkets
  near its stays. The route can be coloured by day, by each day's worst road
  state, or by whether a road of the day has a toll (`colours/0`). Under the
  map, each layer's checkbox shows its marker and says what it is, and the
  legend says what each line look means (ADR 0020).
  """
  use OverlanderWeb, :html

  alias Overlander.Trips.{Contact, Day, Leg, Road, Trip}
  alias OverlanderWeb.TripLive.Labels

  @colours ~w(day state toll)
  @layers Contact.categories() ++ ["supermarket"]

  attr :trip, Trip, required: true
  attr :data, :string, required: true, doc: "`data/1` of the trip"
  attr :view, :any, default: nil, doc: "`view/2`: a day, a part, or nil for the whole trip"
  attr :places, :string, required: true, doc: "`places/2` of the layers turned on"
  attr :shown, :list, default: [], doc: "the layers turned on"
  attr :colour, :string, default: "day", doc: "one of `colours/0`"

  def trip_map(assigns) do
    trip = assigns.trip
    parts = shown_parts(trip)

    assigns =
      assign(assigns,
        missing: missing(trip),
        selected: selected(trip, assigns.view),
        layers: layers(trip),
        view_form: to_form(%{"view" => view_value(assigns.view)}, as: :map),
        colour_form: to_form(%{"colour" => assigns.colour}, as: :map),
        view_options: [
          {gettext("Whole trip"), ""},
          parts != [] &&
            {gettext("Parts between border days"),
             for({n, days} <- parts, do: {part_label(n, days), "part-#{n}"})},
          {gettext("Days"),
           for(day <- trip.days, on_map?(trip, day), do: {day_label(trip, day), "day-#{day.id}"})}
        ],
        parts?: parts != []
      )

    ~H"""
    <section id="trip-map" class="space-y-4 print:hidden">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="text-xl font-semibold flex-1">{gettext("Trip map")}</h2>
        <button
          id="trip-map-all"
          phx-click={JS.push("map_day") |> JS.dispatch("trip-map:show", to: "#trip-map-canvas")}
          aria-pressed={to_string(@view == nil)}
          class="btn btn-sm"
        >
          {gettext("Whole trip")}
        </button>
      </div>
      <.form for={@view_form} id="trip-map-view" phx-change="map_view" class="max-w-md">
        <.input
          field={@view_form[:view]}
          type="select"
          label={gettext("Show on the map")}
          options={Enum.filter(@view_options, & &1)}
        />
        <p :if={@parts?} id="trip-map-parts-note" class="max-w-prose text-sm text-muted">
          {gettext(
            "A part runs from one border day to the next, and a border day is in both. Parts get their country's name once days know their country."
          )}
        </p>
      </.form>
      <div
        id="trip-map-canvas"
        phx-hook="TripMap"
        phx-update="ignore"
        data-map={@data}
        data-selected={@selected}
        data-places={@places}
        data-colour={@colour}
        role="region"
        aria-label={gettext("Map of the whole trip, day by day")}
        aria-describedby="trip-map-legend trip-map-lines"
        class="h-72 sm:h-96 w-full rounded-lg border isolate"
      >
      </div>
      <ul id="trip-map-legend" class="text-sm grid grid-cols-1 sm:grid-cols-2 gap-1">
        <li class="flex items-center gap-2">
          <span aria-hidden="true" class={[end_class(), "rounded-sm bg-primary text-primary-content"]}>
            1
          </span>
          <span aria-hidden="true" class={[end_class(), "rounded-sm bg-base-content text-base-100"]}>
            2
          </span>
          {gettext("Numbered square: the stay where the day sleeps (2–3: days 2 and 3 sleep there)")}
        </li>
        <li class="flex items-center gap-2">
          <span
            aria-hidden="true"
            class={[end_class(), "rounded-full bg-primary text-primary-content"]}
          >
            1
          </span>
          <span
            aria-hidden="true"
            class={[end_class(), "rounded-full bg-base-content text-base-100"]}
          >
            2
          </span>
          {gettext("Numbered circle: where the day ends, no stay yet")}
        </li>
        <li class="flex items-center gap-2">
          <span
            aria-hidden="true"
            class="mx-1 size-4 shrink-0 rotate-45 border-2 border-base-content bg-warning"
          ></span>
          {gettext("Diamond: border crossing")}
        </li>
        <li class="flex items-center gap-2">
          <span aria-hidden="true" class="mx-1.5 size-3 shrink-0 rounded-full bg-primary"></span>
          <span aria-hidden="true" class="mx-1.5 size-3 shrink-0 rounded-full bg-base-content"></span>
          {gettext("Dot: any other stop")}
        </li>
      </ul>
      <.form
        for={@colour_form}
        id="trip-map-options"
        phx-change="map_options"
        class="grid grid-cols-1 sm:grid-cols-2 gap-x-6 gap-y-2"
      >
        <div>
          <.input
            field={@colour_form[:colour]}
            type="select"
            label={gettext("Colour the route by")}
            options={for colour <- colours(), do: {colour_name(colour), colour}}
          />
          <%!-- Each line look as the hook draws it, and what it means in words. --%>
          <ul id="trip-map-lines" class="space-y-1">
            <li :for={{look, dash, text} <- line_legend(@colour)} class="flex items-center gap-2">
              <svg aria-hidden="true" viewBox="0 0 32 8" class="w-8 h-2 shrink-0 overflow-visible">
                <line
                  x1="2"
                  y1="4"
                  x2="30"
                  y2="4"
                  class={look}
                  stroke-width="4"
                  stroke-linecap="round"
                  stroke-dasharray={dash}
                />
              </svg>
              {text}
            </li>
            <li class="text-sm text-muted">{line_note(@colour)}</li>
          </ul>
        </div>
        <fieldset :if={@layers != []} id="trip-map-layers">
          <legend class="mb-1 text-sm font-medium">{gettext("Places on the map")}</legend>
          <%!-- Each layer's marker as the map draws it, and what it is in words. --%>
          <label
            :for={{layer, count} <- @layers}
            id={"trip-map-layer-#{layer}"}
            class="flex min-h-11 items-center gap-2 cursor-pointer"
          >
            <input
              type="checkbox"
              name="layers[]"
              value={layer}
              checked={layer in @shown}
              class="checkbox checkbox-sm"
            />
            <span aria-hidden="true" class={[place_class(), "size-7 shrink-0"]}>
              <.icon name={layer_icon(layer)} class="size-4" />
            </span>
            {layer_name(layer, count)}
          </label>
          <p class="text-sm text-muted">
            {gettext(
              "Only places stored on the trip: contacts with a place, and supermarkets near its stays."
            )}
          </p>
        </fieldset>
      </.form>
      <div :if={@missing != []} id="trip-map-missing" class="space-y-2">
        <h3 class="text-lg font-semibold">{gettext("Not on the map")}</h3>
        <ul class="list-disc pl-5">
          <li :for={{day, leg} <- @missing} id={missing_id(day, leg)}>
            {missing_text(@trip, day, leg)}
          </li>
        </ul>
      </div>
    </section>
    """
  end

  # The numbered markers' look, in the legend as on the map (trip_map_hook.js).
  # shortcut: their numbers stay 12 px, under the 14 px floor (ADR 0014), as the hook
  # sizes each marker for them, revisit with #234
  defp end_class,
    do:
      "min-w-6 h-6 px-1 shrink-0 flex items-center justify-center text-xs font-bold border-2 border-base-100"

  # A place's marker, in the legend as on the map (trip_map_hook.js).
  defp place_class,
    do:
      "flex items-center justify-center rounded-full border-2 border-base-content bg-base-100 text-base-content"

  @doc "How the route can be coloured: by day, by each day's worst road state, by toll."
  @spec colours() :: [String.t()]
  def colours, do: @colours

  defp colour_name("day"), do: gettext("Day")
  defp colour_name("state"), do: gettext("Road state")
  defp colour_name("toll"), do: gettext("Toll")

  # Each line look of a colouring as trip_map_hook.js draws it: {class, dash,
  # words}. The dashes tell the looks apart without colour.
  defp line_legend("day"),
    do: [
      {"stroke-primary", nil, gettext("A day: solid")},
      {"stroke-base-content", "8 8", gettext("The day after it: dashed")}
    ]

  defp line_legend("state"),
    do: [
      {"stroke-success", nil, gettext("Roads fine: solid")},
      {"stroke-warning", "10 10", gettext("Roads need attention: dashed")},
      {"stroke-error", "14 10 1 10", gettext("Roads at risk: dash and dot")},
      {"stroke-base-content/60", "1 9", gettext("No recent data, or no roads yet: dotted")}
    ]

  defp line_legend("toll"),
    do: [
      {"stroke-primary", nil, gettext("A road of the day has a toll: solid")},
      {"stroke-base-content", "10 10", gettext("No toll on the day's roads: dashed")},
      {"stroke-base-content/60", "1 9", gettext("No roads yet: dotted")}
    ]

  defp line_note("day"),
    do:
      gettext(
        "Neighbouring days alternate colour and solid or dashed lines. A line follows the road once it is known, else it is straight."
      )

  defp line_note("state"),
    do:
      gettext(
        "A day's whole route takes the worst state among the roads listed for the day; a road has no line of its own."
      )

  defp line_note("toll"),
    do:
      gettext(
        "A road has a toll when its toll is filled in; the day's whole route takes the look."
      )

  @doc "The colouring asked for, if it is one of `colours/0`, else by day."
  @spec colour(term()) :: String.t()
  def colour(colour) when colour in @colours, do: colour
  def colour(_colour), do: "day"

  # The marker's icon per layer, in the legend as on the map.
  defp layer_icon("insurer"), do: "hero-shield-check-mini"
  defp layer_icon("vet"), do: "hero-heart-mini"
  defp layer_icon("pet_shop"), do: "hero-shopping-bag-mini"
  defp layer_icon("consulate"), do: "hero-building-library-mini"
  defp layer_icon("garage"), do: "hero-wrench-screwdriver-mini"
  defp layer_icon("hospital"), do: "hero-plus-mini"
  defp layer_icon("charger"), do: "hero-bolt-mini"
  defp layer_icon("emergency"), do: "hero-exclamation-triangle-mini"
  defp layer_icon("other"), do: "hero-map-pin-mini"
  defp layer_icon("supermarket"), do: "hero-shopping-cart-mini"

  defp layer_name("supermarket", count),
    do: gettext("Supermarkets near stays (%{count})", count: count)

  defp layer_name(category, count),
    do: gettext("%{kind} (%{count})", kind: Labels.category(category), count: count)

  @doc """
  The layers the trip has places for, in order: one per contact kind with a
  placed contact, then the supermarkets near its stays; {layer, count}.
  """
  @spec layers(Trip.t()) :: [{String.t(), pos_integer()}]
  def layers(%Trip{} = trip) do
    counts = trip |> all_places() |> Enum.frequencies_by(& &1.layer)
    for layer <- @layers, counts[layer], do: {layer, counts[layer]}
  end

  @doc "The known layers among those asked for, without repeats."
  @spec layer_keys(term()) :: [String.t()]
  def layer_keys(asked) when is_list(asked), do: Enum.uniq(for(l <- asked, l in @layers, do: l))
  def layer_keys(_asked), do: []

  @doc """
  The places of the `shown` layers, as JSON for the hook: [%{icon, at,
  text}]. Contacts without a place are not on the map.
  """
  @spec places(Trip.t(), [String.t()]) :: String.t()
  def places(%Trip{} = trip, shown) do
    for(
      place <- all_places(trip),
      place.layer in shown,
      do: %{icon: layer_icon(place.layer), at: place.at, text: place.text}
    )
    |> Jason.encode!()
  end

  defp all_places(trip) do
    contacts =
      for contact <- trip.contacts, contact.lat != nil do
        text =
          gettext("%{kind}: %{name}", kind: Labels.category(contact.category), name: contact.name)

        open = contact.open_24h && " · " <> gettext("Open 24 h")
        %{layer: contact.category, at: point(contact), text: text <> (open || "")}
      end

    near =
      for day <- trip.days, stay <- near(day), market <- stay.supermarkets do
        {{point(market), market.name}, {stay.name, market.walk_m}}
      end

    # The same supermarket near two stays is one place, near both.
    stays = Enum.group_by(near, &elem(&1, 0), &elem(&1, 1))

    markets =
      for {at, name} = key <- Enum.uniq(Enum.map(near, &elem(&1, 0))) do
        %{layer: "supermarket", at: at, text: market_text(name, stays[key])}
      end

    contacts ++ markets
  end

  defp market_text(name, [{stay, walk_m}]) do
    text = gettext("Supermarket: %{name} · near %{stay}", name: name, stay: stay)
    if walk_m, do: text <> " · " <> gettext("%{metres} m on foot", metres: walk_m), else: text
  end

  # How far on foot differs from stay to stay, so it is left out.
  defp market_text(name, stays),
    do:
      gettext("Supermarket: %{name} · near %{stay}",
        name: name,
        stay: stays |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.join(", ")
      )

  # The stays a day's supermarkets are near: the candidate its stay was
  # picked from, else every candidate compared for it (#120).
  defp near(%Day{lodging: %{stay_candidate_id: id}, stay_candidates: candidates})
       when id != nil do
    case Enum.filter(candidates, &(&1.id == id)) do
      [] -> candidates
      picked -> picked
    end
  end

  defp near(%Day{stay_candidates: candidates}), do: candidates

  @doc """
  The trip in parts between border days, numbered from 1, each with its days:
  a border day ends one part and starts the next, as the day crosses. A
  border day on the first or the last day starts or ends the trip, not a part
  of its own; a trip that does not split in two has no parts.
  """
  # shortcut: parts are named by their days, not their country, revisit with #126
  @spec parts(Trip.t()) :: [{pos_integer(), [Day.t()]}]
  def parts(%Trip{days: days}) do
    parts =
      days
      |> Enum.chunk_while([], &part/2, &{:cont, Enum.reverse(&1), []})
      |> Enum.reject(&(&1 == [] or match?([%Day{is_border_day: true}], &1)))

    if length(parts) > 1,
      do: Enum.map(Enum.with_index(parts, 1), fn {days, n} -> {n, days} end),
      else: []
  end

  defp part(%Day{is_border_day: true} = day, [_ | _] = acc),
    do: {:cont, Enum.reverse([day | acc]), [day]}

  defp part(day, acc), do: {:cont, [day | acc]}

  # The parts with something on the map: the only ones the map can show.
  defp shown_parts(trip),
    do: for({_n, days} = part <- parts(trip), Enum.any?(days, &on_map?(trip, &1)), do: part)

  defp part_label(n, [day]), do: gettext("Part %{n}: Day %{day}", n: n, day: day.position)

  defp part_label(n, days),
    do:
      gettext("Part %{n}: Days %{first}–%{last}",
        n: n,
        first: hd(days).position,
        last: List.last(days).position
      )

  defp day_label(trip, day),
    do:
      Enum.join(
        Enum.reject([Labels.day_heading(trip, day.position), day.title], &is_nil/1),
        " · "
      )

  @doc """
  The view asked for, if the map can show it: `{:day, id}` of a day
  `on_map?/2`, `{:part, n}` of a part with something on the map, else nil
  for the whole trip. Takes the list's value too ("day-12", "part-2").
  """
  @spec view(Trip.t(), term()) :: {:day, integer()} | {:part, pos_integer()} | nil
  def view(%Trip{} = trip, "day-" <> id), do: view(trip, {:day, to_id(id)})
  def view(%Trip{} = trip, "part-" <> n), do: view(trip, {:part, to_id(n)})

  def view(%Trip{} = trip, {:day, id}) do
    if Enum.any?(trip.days, &(&1.id == id && on_map?(trip, &1))), do: {:day, id}
  end

  def view(%Trip{} = trip, {:part, n}) do
    if List.keymember?(shown_parts(trip), n, 0), do: {:part, n}
  end

  def view(_trip, _view), do: nil

  defp to_id(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp view_value(nil), do: ""
  defp view_value({:day, id}), do: "day-#{id}"
  defp view_value({:part, n}), do: "part-#{n}"

  # The days in view, as the hook reads them ("12,13"); nil for the whole trip.
  defp selected(_trip, nil), do: nil
  defp selected(_trip, {:day, id}), do: "#{id}"

  defp selected(trip, {:part, n}) do
    {^n, days} = List.keyfind(parts(trip), n, 0)
    Enum.map_join(days, ",", & &1.id)
  end

  @doc "Whether the day has a stop or somewhere to sleep on the map."
  @spec on_map?(Trip.t(), Day.t()) :: boolean()
  def on_map?(%Trip{} = trip, %Day{} = day),
    do: stay_day(trip, day) != nil or Enum.any?(day.legs, &(&1.stops != []))

  @doc """
  The day whose stay the day sleeps at: its own, else the latest earlier
  day's of more than one night (stays sharing a night are flagged in the
  editor), or nil.
  """
  @spec stay_day(Trip.t(), Day.t()) :: Day.t() | nil
  def stay_day(_trip, %Day{lodging: %{}} = day), do: day

  def stay_day(%Trip{days: days}, %Day{position: position}) do
    days
    |> Enum.filter(fn day ->
      day.lodging && day.position < position && position < day.position + day.lodging.nights
    end)
    |> List.last()
  end

  @doc """
  What the hook draws, as JSON, day by day: %{id, n, label, lines, stops,
  end, state, toll}. A stop is %{at: [lat, lon], text, border}; `end`, where
  the day sleeps or else ends, %{at, text, stay, number}, nil when the day has
  neither. `number` is what the marker shows, nil on the second and later
  nights of a stay, whose marker the first night has. `state` is the day's
  worst road state (`Road.worst/1`) and `toll` whether one of its roads has
  its toll filled in, both nil when the day has no roads.
  """
  @spec data(Trip.t()) :: String.t()
  def data(%Trip{} = trip) do
    trip.days
    |> Enum.map_reduce(nil, fn day, before -> day_data(trip, day, before) end)
    |> elem(0)
    |> Jason.encode!()
  end

  defp day_data(trip, day, before) do
    label = day_label(trip, day)
    placed = for leg <- day.legs, leg.stops != [], do: leg
    stops = Enum.flat_map(placed, & &1.stops)
    host = stay_day(trip, day)
    roads = Enum.map(placed, &(Leg.road(&1) || Enum.map(&1.stops, fn stop -> point(stop) end)))
    finish = finish(label, day, host, List.last(stops), length(trip.days))

    data = %{
      id: day.id,
      n: day.position,
      label: label,
      lines:
        Enum.filter(roads, &match?([_, _ | _], &1)) ++
          joins(before, placed, host && point(host.lodging)),
      stops:
        for(
          stop <- stops,
          do: %{
            at: point(stop),
            text: place_text(label, Labels.kind(stop.kind), stop.name),
            border: stop.kind == "border"
          }
        ),
      end: finish,
      state: Road.worst(day.roads),
      toll: if(day.roads != [], do: Enum.any?(day.roads, &((&1.toll || "") =~ ~r/\S/)))
    }

    {data, (finish && finish.at) || before}
  end

  # Straight from the night before to the first leg, from each leg to the
  # next, and from the last to the stay: [before, first, last, first, ..., stay].
  defp joins(before, placed, stay) do
    [before | Enum.flat_map(placed, &[point(hd(&1.stops)), point(List.last(&1.stops))])]
    |> Kernel.++([stay])
    |> Enum.chunk_every(2)
    |> Enum.filter(fn [from, to] -> from && to && from != to end)
  end

  defp finish(_label, _day, nil, nil, _days), do: nil

  defp finish(label, day, nil, last, _days),
    do: %{
      at: point(last),
      text: place_text(label, Labels.kind(last.kind), last.name),
      stay: false,
      number: "#{day.position}"
    }

  defp finish(label, day, host, _last, days) do
    lodging = host.lodging
    # The trip's last day sleeps there at the latest.
    until = min(day.position + lodging.nights - 1, days)

    number =
      cond do
        host != day -> nil
        until == day.position -> "#{day.position}"
        true -> "#{day.position}–#{until}"
      end

    %{
      at: point(lodging),
      text: place_text(label, gettext("Lodging"), lodging.name),
      stay: true,
      number: number
    }
  end

  defp place_text(label, kind, name),
    do: gettext("%{day} · %{kind}: %{name}", day: label, kind: kind, name: name)

  defp point(%{lat: lat, lon: lon}), do: [lat, lon]

  defp missing(%Trip{days: days} = trip), do: Enum.flat_map(days, &missing_in(trip, &1))

  defp missing_in(trip, day) do
    if on_map?(trip, day),
      do: for(%{stops: []} = leg <- day.legs, do: {day, leg}),
      else: [{day, nil}]
  end

  defp missing_id(day, nil), do: "trip-map-missing-day-#{day.id}"
  defp missing_id(_day, leg), do: "trip-map-missing-leg-#{leg.id}"

  defp missing_text(trip, day, nil),
    do: gettext("%{day}: no stop or stay yet", day: Labels.day_heading(trip, day.position))

  defp missing_text(trip, day, leg),
    do:
      gettext("%{day} · %{leg}: no stops yet",
        day: Labels.day_heading(trip, day.position),
        leg: leg.name
      )
end
