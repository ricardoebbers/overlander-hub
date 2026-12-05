defmodule Overlander.Trips.DaySplit do
  @moduledoc """
  Splits an ordered list of places where the car could stop for the night
  into days (#119): a pure function of the places, the road between each two
  (#112), the owner's limits (`Overlander.Trips.SplitLimits`) and the date and
  time zones of each day it may fill, so the same input always gives the same
  split.

  A day drives from one overnight place to a later one, through the places
  between. It fits when its road time is at most the day's maximum; driving
  starts at the fixed local time, or at sunrise or dawn at its first place on
  that date (#113); it arrives after the road time plus the daily break
  (rounded up to the minute) on the same local date; at least the required
  daylight is left before sunset at its last place; it does not drive past a
  "must stop" place; and, when the owner requires a stay nearby, its last
  place has one (the trip's last place is where it ends, so it never needs
  one).

  A place off the road (a planned trip's town, #210) may carry its `detour`:
  the drive from the road into it and back, which the roads to it and from it
  include. A day that passes through it does not drive that.

  Of the splits that fit, the one with the fewest days wins (a dynamic
  programme over places and days, since a day's sun times depend on its
  date); among those, the one whose smallest daylight margin is largest; then
  the one whose margins spread least (largest minus smallest); then, day by
  day, the one that goes farthest.
  """

  alias Overlander.Trips.{Daylight, SplitLimits, Trip}

  # A day whose last place has no sunset (polar day) counts this margin.
  @all_day 86_400

  @typedoc """
  A place: `drive` is the road from the place before it (`OvernightPlace.drive/2`;
  ignored on the first), `stay` whether a stay lies near it, `detour` (optional)
  the drive into it from the road and back as `{metres, seconds}`.
  """
  @type place :: %{
          required(:lat) => float(),
          required(:lon) => float(),
          required(:must_stop) => boolean(),
          required(:stay) => boolean(),
          required(:drive) => {non_neg_integer(), non_neg_integer()} | :unknown | :no_road | nil,
          optional(:detour) => {non_neg_integer(), non_neg_integer()} | nil
        }

  @typedoc "A day the split may fill: its date, and the zones it starts and ends in."
  @type slot :: %{date: Date.t(), from_zone: String.t(), to_zone: String.t()}

  @typedoc """
  A proposed day, from place `from` to place `to` (indices): its road
  distance and time, when it starts and arrives, the sunset at `to` (`:up`
  when the sun does not set) and the daylight left on arrival, in seconds.
  """
  @type day :: %{
          from: non_neg_integer(),
          to: pos_integer(),
          metres: non_neg_integer(),
          seconds: non_neg_integer(),
          start: DateTime.t(),
          arrival: DateTime.t(),
          sunset: DateTime.t() | :up,
          margin: integer()
        }

  @typedoc """
  A limit a day breaks: more road time than the maximum (`{:drive, seconds}`),
  less daylight left than required (`{:daylight, seconds left}`, negative
  after sunset, nil in polar night), arriving after local midnight, no
  sunrise or dawn to start at, or no stay near its last place.
  """
  @type reason ::
          {:drive, non_neg_integer()}
          | {:daylight, integer() | nil}
          | :past_midnight
          | :no_start
          | :no_stay

  @doc """
  The split of `places` (in order) into days, filling `slots` in order (one
  per stretch between places is always enough). Errors:

    * `:too_few`: fewer than two places;
    * `{:missing, [{index, :unknown | :no_road}]}`: the road to the place at
      `index` from the one before is not known yet, or none was found;
    * `{:no_fit, from, to, day, reasons}`: no split fits. The farthest place
      any split reaches is `from`, and the shortest day on from it, to `to`,
      breaks these limits on day `day` (the day after `from` is first reached).
  """
  @spec propose([place()], SplitLimits.t(), [slot()]) ::
          {:ok, [day()]}
          | {:error,
             :too_few
             | {:missing, [{pos_integer(), :unknown | :no_road}]}
             | {:no_fit, non_neg_integer(), pos_integer(), pos_integer(), [reason()]}}
  def propose([_, _ | _] = places, %SplitLimits{} = limits, slots) do
    missing =
      for {%{drive: drive}, index} <- places |> tl() |> Enum.with_index(1),
          not match?({_, _}, drive),
          do: {index, if(drive == :no_road, do: :no_road, else: :unknown)}

    ctx = %{
      places: List.to_tuple(places),
      limits: limits,
      last: length(places) - 1,
      slots: List.to_tuple(slots)
    }

    if missing == [],
      do: layers(ctx, [0], %{0 => 0}, []),
      else: {:error, {:missing, missing}}
  end

  def propose(_places, _limits, _slots), do: {:error, :too_few}

  # ── Fewest days ────────────────────────────────────────────────────────

  # Layer j holds every day that fits as day j from a place some split
  # reaches in j - 1 days. The first layer that reaches the last place gives
  # the fewest days; one that reaches nothing new means no split fits.
  defp layers(ctx, reach, first_reached, acc) do
    number = length(acc) + 1

    edges =
      if number <= tuple_size(ctx.slots),
        do: for(from <- reach, day <- days_from(ctx, from, number), do: day),
        else: []

    next = edges |> Enum.map(& &1.to) |> Enum.uniq()

    cond do
      ctx.last in next ->
        {:ok, choose(Enum.reverse([edges | acc]), ctx.last)}

      next == [] ->
        diagnose(ctx, first_reached)

      true ->
        first_reached = Enum.reduce(next, first_reached, &Map.put_new(&2, &1, number))
        layers(ctx, next, first_reached, [edges | acc])
    end
  end

  # The days that fit from `from` as day `number`: on to each later place,
  # until the road time is over the maximum or a "must stop" place is reached.
  defp days_from(ctx, from, number) do
    slot = elem(ctx.slots, number - 1)
    start = start(ctx, from, slot)

    (from + 1)..ctx.last//1
    |> Enum.reduce_while({{0, 0}, []}, fn to, {{metres, seconds}, days} ->
      place = elem(ctx.places, to)
      {more_metres, more_seconds} = place.drive
      drive = {metres + more_metres, seconds + more_seconds}
      day = day(ctx, from, to, slot, start, drive)
      days = if match?({:ok, _}, day), do: [elem(day, 1) | days], else: days
      drive = pass(drive, place)

      if elem(drive, 1) > ctx.limits.max_drive_minutes * 60 or place.must_stop,
        do: {:halt, {drive, days}},
        else: {:cont, {drive, days}}
    end)
    |> elem(1)
  end

  # A day on past `place` does not drive into it and back to the road.
  defp pass({metres, seconds}, %{detour: {more_metres, more_seconds}}),
    do: {metres - more_metres, seconds - more_seconds}

  defp pass(drive, _place), do: drive

  # The farthest place reached, and the limits the shortest day on from it
  # breaks on the day after it was first reached.
  defp diagnose(ctx, first_reached) do
    {from, before} = Enum.max_by(first_reached, &elem(&1, 0))
    number = before + 1
    place = elem(ctx.places, from + 1)

    # Too few slots is the caller's mistake: no limit to name.
    reasons =
      with true <- number <= tuple_size(ctx.slots),
           slot = elem(ctx.slots, number - 1),
           {:error, reasons} <-
             day(ctx, from, from + 1, slot, start(ctx, from, slot), place.drive) do
        reasons
      else
        _ -> []
      end

    {:error, {:no_fit, from, from + 1, number, reasons}}
  end

  # ── One day ────────────────────────────────────────────────────────────

  defp start(ctx, from, slot) do
    place = elem(ctx.places, from)

    case ctx.limits.start do
      "time" -> Trip.instant(slot.date, ctx.limits.start_time, slot.from_zone)
      "sunrise" -> rise(Daylight.sun(slot.date, place.lat, place.lon).sun)
      "dawn" -> rise(Daylight.sun(slot.date, place.lat, place.lon).light)
    end
  end

  defp rise({rise, _set}), do: rise
  defp rise(_polar), do: nil

  defp day(ctx, from, to, slot, start, {metres, seconds}) do
    limits = ctx.limits
    place = elem(ctx.places, to)

    drive = if seconds > limits.max_drive_minutes * 60, do: [{:drive, seconds}], else: []
    stay = if limits.stay_nearby and to != ctx.last and not place.stay, do: [:no_stay], else: []

    with {:ok, start} <- (start && {:ok, start}) || {:error, [:no_start | drive ++ stay]},
         # At least a minute on the road, so driving ends after it starts.
         arrival = ceil_minute(DateTime.add(start, max(seconds + limits.break_minutes * 60, 60))),
         {sunset, margin} = margin(Daylight.sun(slot.date, place.lat, place.lon).sun, arrival),
         [] <- drive ++ arrival_reasons(arrival, margin, slot, limits) ++ stay do
      {:ok,
       %{
         from: from,
         to: to,
         metres: metres,
         seconds: seconds,
         start: start,
         arrival: arrival,
         sunset: sunset,
         margin: margin
       }}
    else
      {:error, reasons} -> {:error, reasons}
      reasons -> {:error, reasons}
    end
  end

  # Past local midnight, or too little daylight left (none in polar night).
  defp arrival_reasons(arrival, margin, slot, limits) do
    late =
      if DateTime.to_date(DateTime.shift_zone!(arrival, slot.to_zone)) != slot.date,
        do: [:past_midnight],
        else: []

    if margin == nil or margin < limits.daylight_minutes * 60,
      do: late ++ [{:daylight, margin}],
      else: late
  end

  defp margin({_rise, set}, arrival), do: {set, DateTime.diff(set, arrival)}
  defp margin(:up, _arrival), do: {:up, @all_day}
  defp margin(:down, _arrival), do: {nil, nil}

  defp ceil_minute(%DateTime{} = at) do
    at = DateTime.truncate(at, :second)
    if at.second == 0, do: at, else: DateTime.add(%{at | second: 0}, 60)
  end

  # ── Most even daylight ─────────────────────────────────────────────────

  # Among the splits of `length(layers)` days: the largest smallest margin,
  # then the smallest largest margin with it, then the farthest day by day.
  defp choose(layers, last) do
    margins = layers |> List.flatten() |> Enum.map(& &1.margin) |> Enum.uniq() |> Enum.sort()
    low = last_where(margins, &reaches?(layers, last, &1, @all_day))
    high = first_where(Enum.filter(margins, &(&1 >= low)), &reaches?(layers, last, low, &1))
    walk(layers, last, low, high)
  end

  defp within?(day, low, high), do: day.margin >= low and day.margin <= high

  defp reaches?(layers, last, low, high) do
    layers
    |> Enum.reduce(MapSet.new([0]), fn edges, reach ->
      MapSet.new(for day <- edges, day.from in reach, within?(day, low, high), do: day.to)
    end)
    |> MapSet.member?(last)
  end

  # Which places can still end the trip on time, from the last day back;
  # then, from the first place forward, the day going farthest among them.
  defp walk(layers, last, low, high) do
    ends =
      layers
      |> Enum.reverse()
      |> Enum.scan(MapSet.new([last]), fn edges, ends ->
        MapSet.new(for day <- edges, day.to in ends, within?(day, low, high), do: day.from)
      end)
      |> Enum.reverse()
      |> tl()
      |> Kernel.++([MapSet.new([last])])

    layers
    |> Enum.zip(ends)
    |> Enum.map_reduce(0, fn {edges, ends}, from ->
      day =
        edges
        |> Enum.filter(&(&1.from == from and &1.to in ends and within?(&1, low, high)))
        |> Enum.max_by(& &1.to)

      {day, day.to}
    end)
    |> elem(0)
  end

  # Binary searches over a sorted list for a predicate that turns from true
  # to false (`last_where`) or from false to true (`first_where`); the list's
  # far end holds for the split already found.
  defp last_where(list, fun), do: search(List.to_tuple(list), 0, length(list) - 1, fun, :last)
  defp first_where(list, fun), do: search(List.to_tuple(list), 0, length(list) - 1, fun, :first)

  defp search(tuple, low, low, _fun, _side), do: elem(tuple, low)

  defp search(tuple, low, high, fun, :last) do
    middle = div(low + high + 1, 2)

    if fun.(elem(tuple, middle)),
      do: search(tuple, middle, high, fun, :last),
      else: search(tuple, low, middle - 1, fun, :last)
  end

  defp search(tuple, low, high, fun, :first) do
    middle = div(low + high, 2)

    if fun.(elem(tuple, middle)),
      do: search(tuple, low, middle, fun, :first),
      else: search(tuple, middle + 1, high, fun, :first)
  end
end
