# 25. Plan a trip from an origin and a destination with OSRM, Overpass and the existing day split

Date: 2026-12-03

## Status

Accepted (#203); decided by the coordinator for the owner, who delegated the open questions. Adds no table or column and no dependency; the trip export does not change.

## Context

Building a trip by hand, or typing overnight places one by one for the day split (#119, ADR 0019), is slow. The owner wants to give an origin and a destination and have the server propose the road, the towns to sleep in and the days, as the planner they used before did. That planner also preferred dual carriageways in good condition: in general concession (tolled) roads and, in Brazil, federal roads ("BR-…") over state roads, with via points to keep the road on them. Only free services without a key: the public OSRM demo (already used for legs, ADR 0019) and OpenStreetMap through the Overpass API. Google Places was considered in the issue and left for later.

## Decision

- **Where.** `/trips/plan` (owner only, linked from `/trips`), a LiveView of its own (`TripLive.Plan`) that reuses the stop picker for the origin, the via points (up to 10, in order) and the destination, the editor's split proposal (`SplitPlanner.proposal/1`) and the trip map (`TripMap`). The form takes the trip's name, departure and time zone, the split's limits (ADR 0019, without "stay nearby": a new trip has no stays) and the fewest lodgings a town needs. Nothing is stored before "Save the trip".
- **The road.** One OSRM request through the owner's points with `alternatives=3&steps=true` (`RoadRoute.routes/1`, the same process, User-Agent and one-request-a-second rate as a leg's road, whose call now waits long enough for a plan's request ahead of it; the reply as an encoded polyline, at most 20 MB, 10,000 points and 50,000 steps per route). OSRM offers alternatives only between two points, so with via points there is one route, steered by them.
- **Good roads, estimated.** The demo's car profile cannot be re-weighted, so the planner weighs the routes OSRM offers. A step is on a good road when one of its intersections carries OSRM's `motorway` or `toll` class, or its road number matches a national-highway pattern: `BR-<digits>` (Brazil's federal roads, the owner's rule) or `N<digits>` / `N-<digits>` (the usual numbering of national roads). The patterns are listed once, in `Trips.Planner`. The share of a route's distance on good roads decides: **the route with the largest share among those at most 20% slower than the fastest** (ties: the faster). 20% is a constant (`@max_slower`): about an hour and a half on a day's eight hours, which a better road is worth to the owner and no more. The proposal shows the road's share, the fastest road's time and share when another was chosen, and each day's share, all labelled as an estimate from OSRM's classes and numbers. A state road numbered like a federal one, or a federal road in poor repair, is misjudged; that is the estimate's limit.
- **Towns.** Overpass `node[place~"^(city|town)$"][name]` within 5 km of the chosen road's line: the line is thinned to a point every 5 km along it, asked about in stretches of at most 150 points within 7.5 km (between two points the road strays at most 2.5 km from the straight line Overpass measures from), and only the towns within 5 km of the line itself are kept and have their lodgings counted; lodgings as `nwr[tourism~"^(hotel|motel|guest_house|hostel|apartment)$"]` counted (`out count`) within 3 km of each town, 25 towns per query. One query at a time, a second between them, a 50 s server timeout, a User-Agent and a cache of answers (`Trips.Overpass`), `OVERPASS_URL` to point elsewhere (default `https://overpass-api.de/api/interpreter`). A reply with a `remark` (Overpass ran out of time or memory and sent partial data) counts as no answer. Villages are not asked for (below).
- **Along the road.** Each town is placed at the nearest point of the road's line; the distance driven to it is that point's share of the line scaled to OSRM's distance, and the time and good-road distance are read off the route's steps at that distance. Towns within 5 km of the origin or the destination along the road are the same stop and are left out.
- **Nights.** The candidates are the towns with at least the owner's number of lodgings, plus those the owner forces ("Sleep here", a must-stop place), minus those they leave out. The existing day split (`Trips.day_split/1`, ADR 0019), run on a trip that is not stored, whose overnight places are the origin, the candidates and the destination, picks the nights; a second run on the origin, the nights and the destination gives the days shown and saved. No second splitter. Forcing, dropping or changing a limit proposes again without asking any service; moving a point asks again. Changing a point or the form takes the proposal away until "Plan the trip" again, so what is saved is always what the page shows.
- **Saving** (`Trips.create_planned_trip/3`), in one transaction through the editor's own functions: the trip, its limits, its overnight places (origin, nights, destination; forced towns marked "must stop"), each with its stretch of the chosen road stored as `RouteLeg` stores a road it found, then `apply_day_split/5` with the days the owner saw (refused, and nothing written, if the stored places would split otherwise). The legs' roads then come from the places' stretches (`RouteLeg` reuses a road known for the same two points), so legs follow the road the planner chose, not OSRM's fastest between two towns. History, undo, the map and the export work on it as on any trip.
- **Off the LiveView process.** The asking runs in `start_async/3`, telling the page each step ("Asking OSRM for the road…", "Finding towns… (2 of 3)", "Counting lodgings… (1 of 4)"). OSRM not answering, OSRM finding no road, and Overpass not answering are each said in words, with "Try again" (except when there is no road: the points must move); nothing is stored. A retry asks Overpass nothing it already answered (its cache).

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Every town as an overnight place, legs town to town | A day of 600 km would get a dozen legs through towns the car only passes; the editor keeps one leg per night-to-night stretch |
| Asking OSRM for each night-to-night stretch after the split | The fastest road between two towns is not the road chosen for its quality; slices of the chosen road keep the legs on it, and cost no request |
| Figures per town from a route through every town | A route through every town centre adds each town's detour into every day that passes it |
| A Task under a supervisor of our own, or an Oban job | `start_async/3` already runs it off the LiveView process and ties it to the page; nothing needs to survive the page closing, since nothing is stored until the owner confirms |
| Villages too, or villages when no town fits | Many more lodging queries for places that rarely have enough lodgings; left for a follow-up (#209) if a stretch has no town |
| True dual-carriageway share from Overpass (`highway=motorway\|trunk` with `oneway=yes` near sampled points) | More queries on every plan for a figure OSRM's classes already approximate; a follow-up (#208) |
| A per-trip setting for the 20% | No one asked for it; the constant is one line to change |
| Storing the plan's inputs (lodging rule, via points) on the trip | The trip export would change for data the stored days already carry; re-plan from `/trips/plan` instead |

## Consequences

- A plan costs one OSRM request and, for a 3,000 km road, a handful of Overpass queries; planning the same road again within the server's life asks Overpass nothing.
- The drive from the road into a town's centre (at most 5 km) is not counted in a day's time: the stretch's figures are the road's between the two nearest points (#210).
- Days take the trip's time zone; a trip that crosses into another zone needs the day's zones set in the editor afterwards, as before.
- The quality estimate depends on how OpenStreetMap tags a road and how OSRM passes the tags on; refs that follow other national patterns count as ordinary roads until the pattern list grows.
