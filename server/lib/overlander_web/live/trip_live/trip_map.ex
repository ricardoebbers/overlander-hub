defmodule OverlanderWeb.TripLive.TripMap do
  @moduledoc """
  The whole trip on one map, day by day (#114), above the trip editor's days.
  Each leg follows the road once it is known (`Leg.road/1`), else joins its
  stops; straight lines join one leg to the next, the last stop to the day's
  stay and the night before to the day's first place, so the days follow each
  other. Where a day ends carries its number: in a square at its stay, in a
  circle at its last stop when it has no stay yet. Border crossings (stops of
  the border type) are diamonds. Neighbouring days alternate colour and solid
  or dashed lines, and the legend says all of it in words.

  Picking a day (its card's button, or the day on the map) zooms the map to
  it (`selected`); the `TripMap` hook draws the map and brings the card of a
  day picked on it into view. A day with neither a stop nor a stay, or a leg
  without stops, is listed under the map as not on it.
  """
  use OverlanderWeb, :html

  alias Overlander.Trips.{Day, Leg, Lodging, Trip}
  alias OverlanderWeb.TripLive.Labels

  attr :trip, Trip, required: true
  attr :selected, :integer, default: nil

  def trip_map(assigns) do
    %{trip: trip, selected: selected} = assigns

    # A picked day that was removed since shows the whole trip again.
    assigns =
      assign(assigns,
        missing: missing(trip),
        selected: Enum.find_value(trip.days, &(&1.id == selected && selected))
      )

    ~H"""
    <section id="trip-map" class="space-y-2 print:hidden">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="text-lg font-semibold flex-1">{gettext("Trip map")}</h2>
        <button
          id="trip-map-all"
          phx-click="map_day"
          aria-pressed={to_string(@selected == nil)}
          class="btn btn-sm"
        >
          {gettext("Whole trip")}
        </button>
      </div>
      <%!-- Zoom buttons at least 44 px: Leaflet's are 30 px. --%>
      <div
        id="trip-map-canvas"
        phx-hook="TripMap"
        phx-update="ignore"
        data-map={map_data(@trip)}
        data-selected={@selected}
        role="region"
        aria-label={gettext("Map of the whole trip, day by day")}
        aria-describedby="trip-map-legend"
        class="h-72 sm:h-96 w-full rounded-lg border isolate [&_.leaflet-bar_a]:size-11! [&_.leaflet-bar_a]:leading-11!"
      >
      </div>
      <ul id="trip-map-legend" class="text-sm grid grid-cols-1 sm:grid-cols-2 gap-1">
        <li class="flex items-center gap-2">
          <span aria-hidden="true" class={[end_class(), "rounded-sm bg-primary text-primary-content"]}>1</span>
          {gettext("Numbered square: where the day sleeps, its stay")}
        </li>
        <li class="flex items-center gap-2">
          <span
            aria-hidden="true"
            class={[end_class(), "rounded-full bg-primary text-primary-content"]}
          >
            1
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
          {gettext("Dot: any other stop")}
        </li>
        <li class="flex items-center gap-2 sm:col-span-2">
          <span aria-hidden="true" class="w-6 shrink-0 border-t-4 border-primary"></span>
          <span aria-hidden="true" class="w-6 shrink-0 border-t-4 border-dashed border-base-content"></span>
          {gettext(
            "Neighbouring days alternate colour and solid or dashed lines. A line follows the road once it is known, else it is straight."
          )}
        </li>
      </ul>
      <div :if={@missing != []} id="trip-map-missing" class="text-sm">
        <h3 class="font-medium">{gettext("Not on the map")}</h3>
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
  defp end_class,
    do:
      "size-6 shrink-0 flex items-center justify-center text-xs font-bold border-2 border-base-100"

  @doc "Whether the day has a stop or a stay on the map."
  @spec on_map?(Day.t()) :: boolean()
  def on_map?(%Day{} = day), do: day.lodging != nil or Enum.any?(day.legs, &(&1.stops != []))

  # What the hook draws, day by day: %{id, n, label, lines, stops, end}. A
  # stop is %{at: [lat, lon], text, border}; `end`, where the day ends (its
  # stay, else its last stop), %{at, text, stay} or nil.
  defp map_data(%Trip{} = trip) do
    trip.days
    |> Enum.map_reduce(nil, fn day, before -> day_data(trip, day, before) end)
    |> elem(0)
    |> Jason.encode!()
  end

  defp day_data(trip, day, before) do
    label =
      Enum.join(
        Enum.reject([Labels.day_heading(trip, day.position), day.title], &is_nil/1),
        " · "
      )

    placed = for leg <- day.legs, leg.stops != [], do: leg
    stops = Enum.flat_map(placed, & &1.stops)
    stay = day.lodging && point(day.lodging)
    roads = Enum.map(placed, &(Leg.road(&1) || Enum.map(&1.stops, fn stop -> point(stop) end)))
    finish = finish(label, day.lodging, List.last(stops))

    data = %{
      id: day.id,
      n: day.position,
      label: label,
      lines: Enum.filter(roads, &match?([_, _ | _], &1)) ++ joins(before, placed, stay),
      stops:
        for(
          stop <- stops,
          do: %{at: point(stop), text: stop_text(label, stop), border: stop.kind == "border"}
        ),
      end: finish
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

  defp finish(label, %Lodging{} = lodging, _last),
    do: %{
      at: point(lodging),
      text: "#{label} · #{gettext("Lodging")}: #{lodging.name}",
      stay: true
    }

  defp finish(_label, nil, nil), do: nil

  defp finish(label, nil, last),
    do: %{at: point(last), text: stop_text(label, last), stay: false}

  defp stop_text(label, stop), do: "#{label} · #{Labels.kind(stop.kind)}: #{stop.name}"

  defp point(%{lat: lat, lon: lon}), do: [lat, lon]

  defp missing(%Trip{days: days}), do: Enum.flat_map(days, &missing_in/1)

  defp missing_in(day) do
    if on_map?(day),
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
