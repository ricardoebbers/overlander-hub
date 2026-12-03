# 19. Overnight places and a proposed split into days

Date: 2026-12-03

## Status

Accepted (#119); decided by the coordinator for the owner, who delegated the open questions. Adds a table and a column; the trip export does not change.

## Context

The owner is retiring the route planner they used to split the route into days. Overlander should propose the split from the places where the car could stop for the night and the owner's limits, show it, and write it into the plan only when the owner confirms. The stored plan (days, legs, stops, driving hours) stays the source of truth for alerts, the health board and followers.

## Decision

- **Places.** A trip has an ordered list of overnight places (`trip_overnight_places`): a name, a position picked like a stop (map, address search or "lat, lon") and a "must stop" mark. Each place holds the road from the place before it, exactly as a leg holds the road between its stops (#145, #112): line, metres, seconds and the key of the two points it was asked for, stored by the existing `RouteLeg` job (one OSRM request per second at most, never twice for the same points; roads are reused between legs and places both ways). Until every stretch is known, the proposal lists the stretches still missing instead of guessing a straight-line figure.
- **Limits** are per trip, embedded in `trips.split_limits` (JSON): most driving per day, break time per driving day (added to the arrival, not to the driving limit), daylight that must be left before sunset on arrival, when driving starts (a fixed local time, sunrise or dawn at the day's first place), and whether only places with a stay nearby may be overnight stops. Defaults until saved: 8 h, 1 h, 1 h, 08:00, off.
- **Stay nearby**: a candidate stay (#120) or a chosen stay of the trip within 15 km of the place. 15 km is a town's outskirts, a short drive at the end of a day; a straight line is enough at that scale. The trip's last place is where it ends and never needs one.
- **Algorithm** (`Trips.DaySplit`, a pure function): a dynamic programme over places and days (a day's sun times depend on its date), giving the fewest days within the limits with every "must stop" place an overnight stop. Among those, the split whose smallest daylight margin is largest, then the one whose margins spread least (largest minus smallest), then, day by day, the one that goes farthest. When none fits, it names the farthest place any split reaches, the next stretch, the day and each limit that stretch breaks.
- **Days it fills**: the trip's days in order, skipping the rest days inside a stay of several nights, then new days after the last one.
- **A day's sun times**: the proposal sets each day's `drive_start` from that day's sunrise or dawn at its first place (or the fixed time) and `drive_end` from its arrival, in the day's own zones (ADR 0009). No per-day "start rule" is stored: a day keeps plain driving hours (ADR 0007), so alerts, the dashboard and the export need nothing new. A moved departure (or a day's moved date or zones) does not move them by itself: when driving starts at sunrise or dawn, the proposal marks a day that has its legs but starts driving at another time as "Hours no longer match the sun", and applying writes only that day's hours (keeping its legs, their notes and roads) when the owner ticks "Refresh their hours from the sun" (#184). Without the day's earlier date, hours that moved with the sun cannot be told from hours set by hand, so refreshing is always the owner's choice.
- **Applying** happens only after a review that says, for each proposed day, whether it is added, fills an empty day, is already like that, or was shaped by hand. "Shaped by hand" means the day has legs or driving hours other than the proposal's; those days are kept unless the owner ticks "Replace the days I shaped". Applying writes one leg per stretch (the two places as its stops) and the driving hours, in one transaction, and refuses (writing nothing) when the split worked out again from the stored trip differs from the one reviewed. It never touches a day's title, notes, border mark, required documents, time zones, stay or candidates.
- **Export**: overnight places and limits are not in `trip.schema.json`. Adding them means a schema version, examples and import code for planning data that the days already carry once applied; an imported trip starts with no places.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| A per-day start rule ("sunrise") kept and worked out whenever the date moves | A new day field read by alerts, the dashboard and the export, for what re-applying the split already does (#184) |
| Ranking ties by the daylight margins' variance | Harder to explain than "largest smallest margin, then smallest spread", and no clearer result on a handful of days |
| One leg per day with every place passed as a stop | A new OSRM request for each day's combination of points; one leg per stretch reuses the places' roads |
| Exporting places and limits | A contract change for derived planning data; can come later if the owner moves plans between servers |

## Consequences

- A stretch's road is asked once per pair of points, whether a place or a leg asked first.
- Re-applying a split after changing the limits asks to replace the days a previous apply wrote, since nothing tells those apart from days shaped by hand.
- Days after the last proposed day are left as they are.
