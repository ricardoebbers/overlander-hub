defmodule Overlander.Trips.Planner do
  @moduledoc """
  Plans a trip from an origin and a destination (#203, ADR 0025): the road,
  the towns along it where the car could stop for the night, and the days.

  `find/2` does the asking, slow and off the LiveView process: OSRM's routes
  through the owner's points (`RoadRoute.routes/1`), the one with the best
  roads among those not much slower than the fastest (`choose/1`), the towns
  within 5 km of it (`Overpass.towns/2`, a stretch of the road at a time),
  where it runs on two separate carriageways (`Overpass.dual_carriageways/2`,
  #208), the drive from the road into each and back (`RoadRoute.there_and_back/1`,
  a batch of towns at a time, #210) and the lodgings within 3 km of each
  (`Overpass.lodgings/2`, a batch of towns at a time). Each town gets its
  place along the road: the nearest point of the road's line, and the
  distance, time and good-road distance driven to it, read from the route's
  steps, and the dual-carriageway distance, read from the points measured.

  `propose/6` is pure and quick, so forcing or dropping a town, or changing a
  limit, asks nothing again. The towns with at least the owner's number of
  lodgings (or forced) are the candidates; the existing day split
  (`Overlander.Trips.day_split/1`, ADR 0019) picks the nights among them,
  and a second run over the nights alone gives the proposal that saving
  writes (`Overlander.Trips.create_planned_trip/3`), whose stretches are the
  chosen road between two nights, with the drive off it into the night's
  town and back onto it. A day that only passes a town does not drive into
  it (the town's `detour`).

  When no split fits, the stretch the split names (two candidates in a row
  more than a day apart) is where villages could help (#209): the proposal
  gives the parts of it not asked about yet, and `find_villages/3` adds the
  villages along those parts only, with their lodgings, as towns.

  Road quality is an estimate from OSRM's data, not from a survey: a step
  counts as a good road when one of its intersections carries a class in
  `@good_classes` or its road number matches `@national_refs`. It alone
  chooses among OSRM's routes. The chosen road's dual carriageways are read
  from OpenStreetMap at the points the towns are asked about (one every
  `@line_spacing_m`): a point counts when a carriageway of one passes within
  `@dual_radius_m`, and the road between two points counts half for each.
  """

  alias Overlander.Trips
  alias Overlander.Trips.{Day, Leg, OvernightPlace, Overpass, PlanRequest, RoadRoute, Stop, Trip}

  # A route with better roads is chosen only while it takes at most this much
  # longer than the fastest: past it, the time lost outweighs the road.
  @max_slower 1.2

  # OSRM's road classes that mean a better road: a motorway (dual
  # carriageway, no crossings) or a toll road (in Brazil, mostly concessions
  # kept by their operator).
  @good_classes ~w(motorway toll)

  # Road numbers of national highways, which tend to be kept better than
  # state and local roads. The only place they are listed:
  #   * "BR-…": Brazil's federal highways (the owner's rule);
  #   * "N…" followed by a number ("N1", "N-340"): the usual numbering of
  #     national roads where states use other letters.
  # A step with several numbers ("SP-000;BR-000") counts when any matches.
  @national_refs [~r/^BR-\d/, ~r/^N-?\s?\d/]

  @town_radius_m 5_000
  @lodging_radius_m 3_000
  # The road is asked about in points this far apart along it, so a long road
  # takes few queries. Between two of them the road strays at most half that
  # from the straight line Overpass measures from, so the query reaches that
  # much further and the towns are then kept by their distance from the road.
  @line_spacing_m 5_000
  @query_radius_m @town_radius_m + div(@line_spacing_m, 2)
  # A town this close to the origin or the destination along the road is
  # the same stop.
  @end_gap_m 5_000
  @max_towns 1_000
  @earth_radius_m 6_371_000
  # A point of OSRM's line is a node of the road it drives on, give or take a
  # metre; a little more leaves room for a road redrawn since, not for a road
  # alongside.
  @dual_radius_m 10

  @type progress ::
          :route
          | {:towns | :dual | :villages | :drives | :lodgings, pos_integer(), pos_integer()}

  # A stretch of the road's line: the indexes of its first and last points.
  @type stretch :: {non_neg_integer(), non_neg_integer()}

  @doc "How much slower than the fastest a better road may be, as a percentage."
  def max_slower_percent, do: round((@max_slower - 1) * 100)

  def town_radius_km, do: div(@town_radius_m, 1000)
  def lodging_radius_km, do: div(@lodging_radius_m, 1000)
  def line_spacing_km, do: div(@line_spacing_m, 1000)

  # ── Finding ────────────────────────────────────────────────────────────

  @doc """
  The road through `points` (origin, via points, destination: maps with
  `lat` and `lon`) and the towns along it. Calls `progress` with each step
  (`:route`, `{:towns, n, of}`, `{:dual, n, of}`, `{:drives, n, of}`,
  `{:lodgings, n, of}`). Errors name the service that did not answer:
  `{:osrm, :no_route | :unavailable}`, `{:overpass, :unavailable}`, or
  `{:overpass, :dual}` for the dual carriageways.
  """
  @spec find([map()], (progress() -> any())) ::
          {:ok, map()}
          | {:error, {:osrm, :no_route | :unavailable} | {:overpass, :unavailable | :dual}}
  def find(points, progress \\ fn _ -> :ok end) do
    progress.(:route)

    with {:ok, routes} <- tag(RoadRoute.routes(points), :osrm),
         {route, fastest} = routes |> Enum.map(&weigh/1) |> choose(),
         {:ok, towns} <- find_towns(route.line, progress),
         # shortcut: only the chosen road is measured and the estimate alone chooses, revisit with #251
         {:ok, dual} <- measure_dual(route, progress),
         {:ok, towns} <-
           towns |> place_towns(route, dual) |> measure_detours(route.line, progress),
         {:ok, counts} <- count_lodgings(towns, progress) do
      {:ok,
       %{
         route: route,
         fastest: fastest,
         offered: length(routes),
         towns: Enum.zip_with(towns, counts, &Map.put(&1, :lodgings, &2)),
         # `{metres, dual-carriageway metres}` driven up to each point measured.
         dual: dual,
         # The stretches villages were asked for along.
         searched: []
       }}
    end
  end

  @doc """
  `found` with the villages along `stretches` of its road (from a proposal's
  `village_stretches`) among its towns, in road order, each with its
  lodgings, and the stretches marked as asked about. Calls `progress` with
  `{:villages, n, of}`, `{:drives, n, of}` and `{:lodgings, n, of}`.
  """
  @spec find_villages(map(), [stretch()], (progress() -> any())) ::
          {:ok, map()} | {:error, {:overpass | :osrm, :unavailable}}
  def find_villages(found, stretches, progress \\ fn _ -> :ok end) do
    known = MapSet.new(found.towns, & &1.id)

    chunks =
      Enum.flat_map(stretches, fn {first, last} ->
        found.route.line
        |> Enum.slice(first..last//1)
        |> thin()
        |> chunk(Overpass.max_village_points())
      end)

    with {:ok, villages} <- ask_along(chunks, &Overpass.villages/2, :villages, progress),
         {:ok, villages} <-
           villages
           |> Enum.reject(&(&1.id in known))
           |> place_towns(found.route, found.dual)
           |> Enum.filter(&along?(&1, stretches))
           |> Enum.take(max(@max_towns - length(found.towns), 0))
           |> measure_detours(found.route.line, progress),
         {:ok, counts} <- count_lodgings(villages, progress) do
      villages = Enum.zip_with(villages, counts, &Map.put(&1, :lodgings, &2))

      {:ok,
       %{
         found
         | towns: Enum.sort_by(found.towns ++ villages, & &1.metres),
           searched: found.searched ++ stretches
       }}
    end
  end

  # Whether a placed town's nearest point of the road is on one of `stretches`.
  defp along?(%{cut: {i, _}}, stretches),
    do: Enum.any?(stretches, fn {first, last} -> i >= first and i < last end)

  defp tag({:ok, _} = ok, _service), do: ok
  defp tag({:error, reason}, service), do: {:error, {service, reason}}

  @doc """
  A route with its steps' profile: `{metres, seconds, good metres}` driven
  up to the end of each step, from `{0, 0, 0}`, and the share of its
  distance on good roads.
  """
  @spec weigh(map()) :: map()
  def weigh(route) do
    profile =
      Enum.scan(route.steps, {0.0, 0.0, 0.0}, fn step, {m, s, q} ->
        {m + step.metres, s + step.seconds, q + if(good?(step), do: step.metres, else: 0.0)}
      end)

    profile =
      case List.last(profile) do
        {m, _s, _q} when m > 0 -> [{0.0, 0.0, 0.0} | profile]
        # No steps to read: the route's own figures, none of it known good.
        _ -> [{0.0, 0.0, 0.0}, {route.metres / 1, route.seconds / 1, 0.0}]
      end

    {metres, seconds, good} = List.last(profile)

    %{
      line: route.line,
      metres: metres,
      seconds: seconds,
      share: if(metres > 0, do: good / metres, else: 0.0),
      profile: List.to_tuple(profile)
    }
  end

  @doc "Whether a step is on a good road: its classes or its road number."
  @spec good?(map()) :: boolean()
  def good?(step) do
    Enum.any?(step.classes, &(&1 in @good_classes)) or
      Enum.any?(String.split(step.ref || "", ";"), fn ref ->
        ref = String.trim(ref)
        Enum.any?(@national_refs, &Regex.match?(&1, ref))
      end)
  end

  @doc """
  The weighed route with the largest share of good roads among those at most
  #{round((@max_slower - 1) * 100)}% slower than the fastest (ties: the
  faster), and the fastest.
  """
  @spec choose([map()]) :: {map(), map()}
  def choose([_ | _] = routes) do
    fastest = Enum.min_by(routes, & &1.seconds)

    chosen =
      routes
      |> Enum.filter(&(&1.seconds <= fastest.seconds * @max_slower))
      |> Enum.max_by(&{&1.share, -&1.seconds})

    {chosen, fastest}
  end

  defp find_towns(line, progress) do
    line
    |> thin()
    |> chunk(Overpass.max_line_points())
    |> ask_along(&Overpass.towns/2, :towns, progress)
  end

  # Points in pieces of at most `size` that share their ends, so no stretch
  # between two points is left out.
  defp chunk(points, size) do
    points
    |> Enum.chunk_every(size, size - 1)
    |> Enum.filter(&match?([_, _ | _], &1))
  end

  # The places `ask` finds along each piece of the road, one piece at a time.
  defp ask_along(chunks, ask, step, progress) do
    chunks
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {chunk, n}, {:ok, acc} ->
      progress.({step, n, length(chunks)})

      case ask.(chunk, @query_radius_m) do
        {:ok, towns} -> {:cont, {:ok, acc ++ towns}}
        {:error, reason} -> {:halt, {:error, {:overpass, reason}}}
      end
    end)
    |> case do
      {:ok, towns} -> {:ok, towns |> Enum.uniq_by(& &1.id) |> Enum.take(@max_towns)}
      error -> error
    end
  end

  defp thin(line), do: line |> thin_along() |> Enum.map(&elem(&1, 0))

  # The line's first point, then one each @line_spacing_m driven along it,
  # and its last, each with the distance along the line to it.
  defp thin_along(line) do
    [first | rest] = Enum.zip(line, cumulative(line))

    {kept, _mark, last} =
      Enum.reduce(rest, {[first], 0.0, first}, fn {_, along} = point, {kept, mark, _previous} ->
        if along - mark >= @line_spacing_m,
          do: {[point | kept], along, point},
          else: {kept, mark, point}
      end)

    kept = if last != hd(kept), do: [last | kept], else: kept
    Enum.reverse(kept)
  end

  # `{metres, dual-carriageway metres}` driven up to each point of the road
  # asked about (#208), from `{0, 0}`, in the road's metres (the line is
  # simplified, as for the towns): the road between two points counts half
  # for each point on a dual carriageway.
  defp measure_dual(route, progress) do
    points = thin_along(route.line)
    {_, line_length} = List.last(points)
    scale = if line_length > 0, do: route.metres / line_length, else: 0.0

    asked =
      points
      |> Enum.map(&elem(&1, 0))
      |> in_batches(Overpass.max_line_points(), :dual, progress, fn batch ->
        Overpass.dual_carriageways(batch, @dual_radius_m)
      end)

    case asked do
      {:ok, dual} ->
        profile =
          points
          |> Enum.zip(dual)
          |> Enum.chunk_every(2, 1, :discard)
          |> Enum.scan({0.0, 0.0}, fn [{{_, a}, dual_a}, {{_, b}, dual_b}], {_, d} ->
            {b * scale, d + (b - a) * scale * (half(dual_a) + half(dual_b))}
          end)

        {:ok, List.to_tuple([{0.0, 0.0} | profile])}

      {:error, _} ->
        {:error, {:overpass, :dual}}
    end
  end

  defp half(true), do: 0.5
  defp half(false), do: 0.0

  defp count_lodgings(towns, progress) do
    in_batches(towns, Overpass.max_batch(), :lodgings, progress, fn batch ->
      tag(Overpass.lodgings(batch, @lodging_radius_m), :overpass)
    end)
  end

  # Each town with the drive from its nearest point of the road into it and
  # back (#210), as `way_in` and `way_out`; a town OSRM finds no road to from
  # there is left out, never given a straight-line figure.
  defp measure_detours(towns, line, progress) do
    line = List.to_tuple(line)

    measured =
      in_batches(towns, RoadRoute.max_pairs(), :drives, progress, &drives(&1, line))

    with {:ok, drives} <- measured do
      towns =
        for {town, {way_in, way_out}} <- Enum.zip(towns, drives),
            do: Map.merge(town, %{way_in: way_in, way_out: way_out})

      {:ok, towns}
    end
  end

  defp drives(towns, line) do
    pairs =
      for %{cut: {i, foot}} = town <- towns, do: {foot, bearing(line, i), [town.lat, town.lon]}

    case RoadRoute.there_and_back(pairs) do
      {:ok, drives} ->
        {:ok, drives}

      # OSRM refused the table (a point it cannot place on a road): each town
      # is asked alone, and one it refuses alone has no road, so one town does
      # not stop the plan. Costs a request per town, only then.
      {:error, :no_route} when length(towns) > 1 ->
        in_batches(towns, 1, :alone, fn _ -> :ok end, &drives(&1, line))

      {:error, :no_route} ->
        {:ok, [nil]}

      {:error, :unavailable} ->
        {:error, {:osrm, :unavailable}}
    end
  end

  # The direction of travel along the line's segment `i`, in whole degrees
  # clockwise from north; nil where the segment has no length.
  defp bearing(line, i) do
    [lat1, lon1] = a = elem(line, i)
    [lat2, lon2] = b = elem(line, min(i + 1, tuple_size(line) - 1))

    if a == b do
      nil
    else
      [phi1, phi2, dlambda] = Enum.map([lat1, lat2, lon2 - lon1], &(&1 * :math.pi() / 180))
      y = :math.sin(dlambda) * :math.cos(phi2)

      x =
        :math.cos(phi1) * :math.sin(phi2) - :math.sin(phi1) * :math.cos(phi2) * :math.cos(dlambda)

      Integer.mod(round(:math.atan2(y, x) * 180 / :math.pi()), 360)
    end
  end

  # What `ask` answers for `items`, a batch of `size` at a time, in order.
  defp in_batches(items, size, step, progress, ask) do
    batches = Enum.chunk_every(items, size)

    batches
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {batch, n}, {:ok, acc} ->
      progress.({step, n, length(batches)})

      case ask.(batch) do
        {:ok, answers} -> {:cont, {:ok, acc ++ answers}}
        error -> {:halt, error}
      end
    end)
  end

  # Each town within @town_radius_m of the road at its nearest point, in road
  # order, but those at its ends.
  defp place_towns(towns, route, dual) do
    line = List.to_tuple(route.line)
    along = route.line |> cumulative() |> List.to_tuple()
    line_length = elem(along, tuple_size(along) - 1)

    for town <- towns,
        {cut, on_line, offset} = project(line, along, [town.lat, town.lon]),
        offset <= @town_radius_m,
        # The line is simplified: its length is scaled to the road's.
        metres = if(line_length > 0, do: on_line / line_length * route.metres, else: 0.0),
        metres >= @end_gap_m and metres <= route.metres - @end_gap_m do
      [seconds, good] = at(route.profile, metres)
      [dual] = at(dual, metres)

      Map.merge(town, %{
        offset: round(offset),
        metres: metres,
        seconds: seconds,
        good: good,
        dual: dual,
        cut: cut
      })
    end
    |> Enum.sort_by(& &1.metres)
  end

  defp cumulative([first | rest]) do
    rest
    |> Enum.scan({first, 0.0}, fn point, {previous, total} ->
      {point, total + distance(previous, point)}
    end)
    |> Enum.map(&elem(&1, 1))
    |> then(&[0.0 | &1])
  end

  # The nearest point of the line to `point`: {{segment, the point}, the
  # distance along the line to it, its distance from `point`}, on a local
  # flat projection of each segment (a few km long at most).
  defp project(line, along, [lat, lon] = point) do
    0..max(tuple_size(line) - 2, 0)//1
    |> Enum.map(fn i ->
      [alat, alon] = a = elem(line, i)
      [blat, blon] = b = elem(line, min(i + 1, tuple_size(line) - 1))
      k = :math.cos(alat * :math.pi() / 180)
      {bx, by} = {(blon - alon) * k, blat - alat}
      {px, py} = {(lon - alon) * k, lat - alat}
      length2 = bx * bx + by * by
      t = if length2 > 0, do: min(max((px * bx + py * by) / length2, 0.0), 1.0), else: 0.0
      foot = [Float.round(alat + t * (blat - alat), 5), Float.round(alon + t * (blon - alon), 5)]
      {{i, foot}, elem(along, i) + t * distance(a, b), distance(point, foot)}
    end)
    |> Enum.min_by(&elem(&1, 2))
  end

  # The figures after the metres in a profile (`{metres, seconds, good
  # metres}` at the ends of the steps, or `{metres, dual metres}` at the
  # points measured) at `metres` along the route, between the entries around it.
  defp at(profile, metres) do
    i = step_at(profile, metres, 0, tuple_size(profile) - 1)
    a = elem(profile, i)
    b = elem(profile, min(i + 1, tuple_size(profile) - 1))
    {m0, m1} = {elem(a, 0), elem(b, 0)}
    t = if m1 > m0, do: min(max((metres - m0) / (m1 - m0), 0.0), 1.0), else: 0.0
    for k <- 1..(tuple_size(a) - 1)//1, do: elem(a, k) + t * (elem(b, k) - elem(a, k))
  end

  # The last entry at or before `metres` (binary search).
  defp step_at(_profile, _metres, low, low), do: low

  defp step_at(profile, metres, low, high) do
    middle = div(low + high + 1, 2)

    if elem(elem(profile, middle), 0) <= metres,
      do: step_at(profile, metres, middle, high),
      else: step_at(profile, metres, low, middle - 1)
  end

  # Great-circle distance in metres between two [lat, lon] points.
  defp distance([lat1, lon1], [lat2, lon2]) do
    dphi = (lat2 - lat1) * :math.pi() / 180
    dlambda = (lon2 - lon1) * :math.pi() / 180

    a =
      :math.pow(:math.sin(dphi / 2), 2) +
        :math.cos(lat1 * :math.pi() / 180) * :math.cos(lat2 * :math.pi() / 180) *
          :math.pow(:math.sin(dlambda / 2), 2)

    2 * @earth_radius_m * :math.asin(min(1.0, :math.sqrt(a)))
  end

  # ── Proposing ──────────────────────────────────────────────────────────

  @doc """
  The proposal for `found` (from `find/2`) under `request`, from `origin` to
  `destination` (named places with `name`, `lat` and `lon`), with the towns
  whose ids are in `forced` as nights that must be kept and those in `dropped`
  left out. Returns:

    * `candidates`: the towns the night may be picked from, in road order;
    * `nights`: the ids of the towns picked;
    * `trip`: the trip saving writes (not stored): the request's name,
      departure, zone and limits, and the origin, the nights and the
      destination as its overnight places, each with the road from the one
      before (a stretch of the chosen road);
    * `split`: `Trips.day_split/1` of that trip, or of the candidates when
      no split of them fits (its error names the stretch);
    * `good`: the estimated share of good roads per proposed day (by position);
    * `dual`: the share on dual carriageways per proposed day, from
      OpenStreetMap (#208);
    * `village_stretches`: when no split fits, the parts of the stretch the
      split names that villages were not asked for along yet (`found.searched`),
      for `find_villages/3`; otherwise none.
  """
  @spec propose(map(), PlanRequest.t(), map(), map(), MapSet.t(), MapSet.t()) :: map()
  def propose(found, %PlanRequest{} = request, origin, destination, forced, dropped) do
    route = found.route
    {last_cut, last_point} = {tuple_size(List.to_tuple(route.line)) - 2, List.last(route.line)}

    start =
      Map.merge(origin, %{
        metres: 0.0,
        seconds: 0.0,
        good: 0.0,
        dual: 0.0,
        cut: {0, hd(route.line)},
        must_stop: false,
        # The road starts and ends at the owner's points.
        way_in: {0, 0},
        way_out: {0, 0}
      })

    {_m, _s, good} = elem(route.profile, tuple_size(route.profile) - 1)
    {_m, dual} = elem(found.dual, tuple_size(found.dual) - 1)

    finish =
      Map.merge(destination, %{
        metres: route.metres,
        seconds: route.seconds,
        good: good,
        dual: dual,
        cut: {max(last_cut, 0), last_point},
        must_stop: false,
        way_in: {0, 0},
        way_out: {0, 0}
      })

    candidates =
      for town <- found.towns,
          town.id not in dropped,
          town.id in forced or town.lodgings >= request.min_lodgings,
          do: Map.put(town, :must_stop, town.id in forced)

    records = [start | candidates] ++ [finish]
    first = trip(request, records, route.line)

    case Trips.day_split(first) do
      {:ok, days} ->
        nights = for day <- Enum.drop(days, -1), do: Enum.at(records, day.to.position - 1)
        records = [start | nights] ++ [finish]
        trip = trip(request, records, route.line)
        split = Trips.day_split(trip)

        %{
          candidates: candidates,
          nights: MapSet.new(nights, & &1.id),
          trip: trip,
          split: split,
          good: share_by_day(split, records, :good),
          dual: share_by_day(split, records, :dual),
          village_stretches: []
        }

      error ->
        %{
          candidates: candidates,
          nights: MapSet.new(),
          trip: first,
          split: error,
          good: %{},
          dual: %{},
          village_stretches: village_stretches(error, records, found.searched)
        }
    end
  end

  # The road between the two places in a row the split could not join in a
  # day (no candidate lies between them), less what was asked about already.
  # A night between helps a day that drives too long or arrives too late, not
  # one with no sunrise to start at.
  defp village_stretches({:error, {:no_fit, from, to, _day, reasons}}, records, searched) do
    records = List.to_tuple(records)
    {first, _} = elem(records, from.position - 1).cut
    {last, _} = elem(records, to.position - 1).cut
    if :no_start in reasons, do: [], else: unsearched({first, last + 1}, searched)
  end

  defp village_stretches(_split, _records, _searched), do: []

  # The parts of `{first, last}` outside the `searched` stretches.
  defp unsearched({first, last}, searched) do
    {from, parts} =
      searched
      |> Enum.sort()
      |> Enum.reduce({first, []}, fn {a, b}, {from, parts} ->
        cond do
          b <= from or a >= last -> {from, parts}
          a > from -> {b, [{from, a} | parts]}
          true -> {b, parts}
        end
      end)

    parts = if from < last, do: [{from, last} | parts], else: parts
    Enum.reverse(parts)
  end

  # The share of each day's road that `key` (good, dual) counts.
  defp share_by_day({:ok, days}, records, key) do
    records = List.to_tuple(records)

    Map.new(days, fn day ->
      from = elem(records, day.from.position - 1)
      to = elem(records, day.to.position - 1)
      metres = to.metres - from.metres
      counted = Map.fetch!(to, key) - Map.fetch!(from, key)
      {day.position, if(metres > 0, do: counted / metres, else: 0.0)}
    end)
  end

  defp share_by_day(_split, _records, _key), do: %{}

  # A trip that is not stored: what saving writes, and what the day split reads.
  defp trip(request, records, line) do
    line = List.to_tuple(line)

    places =
      for {record, position} <- Enum.with_index(records, 1) do
        {in_metres, in_seconds} = record.way_in
        {out_metres, out_seconds} = record.way_out

        %OvernightPlace{
          position: position,
          name: record.name,
          lat: record.lat,
          lon: record.lon,
          must_stop: record.must_stop,
          detour: {in_metres + out_metres, in_seconds + out_seconds}
        }
      end

    places =
      for {place, previous_place, record, previous} <-
            Enum.zip([places, [nil | places], records, [nil | records]]) do
        if previous, do: road(previous_place, place, previous, record, line), else: place
      end

    %Trip{
      name: request.name,
      departure_date: request.departure_date,
      departure_time: request.departure_time,
      time_zone: request.time_zone,
      split_limits: request.limits,
      days: [],
      contacts: [],
      overnight_places: places
    }
  end

  # The stretch of the chosen road from `previous` to `place`: its line from
  # town to town through the road between their nearest points, and the
  # distance and time driven out of `previous` onto the road, along it
  # between those points (whole numbers, so stretches add up to the road's)
  # and off it into `place` (#210).
  # shortcut: the map joins the road to a town with a straight line (OSRM's table gives no line), revisit with #248
  defp road(previous_place, place, previous, record, line) do
    {i, from} = previous.cut
    {j, to} = record.cut
    between = for k <- (i + 1)..j//1, do: elem(line, k)
    {out_metres, out_seconds} = previous.way_out
    {in_metres, in_seconds} = record.way_in

    %{
      place
      | route: [[previous.lat, previous.lon], from] ++ between ++ [to, [record.lat, record.lon]],
        route_key: RoadRoute.key([previous_place, place]),
        route_metres:
          out_metres + max(round(record.metres) - round(previous.metres), 0) + in_metres,
        route_seconds:
          out_seconds + max(round(record.seconds) - round(previous.seconds), 0) + in_seconds
    }
  end

  @doc """
  The proposed trip with its days, legs and stops (not stored), for the
  trip map: each leg along its stretch of the road.
  """
  @spec map_trip(map()) :: Trip.t()
  def map_trip(%{trip: trip, split: {:ok, days}}) do
    places = List.to_tuple(trip.overnight_places)

    days =
      for day <- days do
        %Day{
          id: day.position,
          position: day.position,
          legs: for({leg, n} <- Enum.with_index(day.legs, 1), do: map_leg(day, leg, n, places)),
          lodging: nil,
          roads: [],
          stay_candidates: [],
          is_border_day: false
        }
      end

    %{trip | days: days}
  end

  def map_trip(%{trip: trip}), do: trip

  # Leg `n` of a proposed day runs to the day's first place plus `n`, whose
  # road it takes.
  defp map_leg(day, leg, n, places) do
    place = elem(places, day.from.position + n - 1)

    %Leg{
      id: day.position * 1000 + n,
      position: n,
      name: leg.name,
      stops:
        for(
          {stop, k} <- Enum.with_index(leg.stops, 1),
          do: %Stop{position: k, name: stop.name, kind: stop.kind, lat: stop.lat, lon: stop.lon}
        ),
      route: place.route,
      route_key: place.route_key
    }
  end
end
