# 9. A day has its own time zone, and a day that crosses zones names the one it ends in

Date: 2026-12-04

## Status

Accepted (#125). Changes `contracts/trip.schema.json` from 0.3.0 to 0.4.0; the owner confirmed it before merging.

## Context

A trip has one `time_zone`, the origin's. Day dates, driving hours ([ADR 0007](0007-driving-hours-per-day.md)), the road/parked choice for alerts and the "is this border day still ahead" check all read the clock in it. On a route that crosses time zones, every day after the first crossing is planned and judged in the wrong local time, and the day of the crossing has two local times: the one it starts in and the one it ends in.

#125 leaves two choices open: where the zone lives (per day, or per stop with the day following its first and last stop) and what "driving ends" means on a day that crosses zones.

## Decision

- A day gets two optional fields, `time_zone` and `end_time_zone` (IANA names, checked like the trip's). `time_zone` is the zone the day starts in; blank means the trip's. `end_time_zone` is the zone it ends in, set only on a day that crosses into another zone; blank means the zone it starts in. Blank fields are stored as NULL, so every existing day keeps reading the trip's zone.
- Which local time each field is in:
  - the day's date (still departure date + N − 1, AD-10) and `drive_start`: the zone the day starts in;
  - `drive_end` and the check-in of the stay that starts on the day: the zone it ends in (the car is parked there for the night);
  - a stay's check-out: the zone its check-out day starts in, or the check-in's zone when that day is past the last day.
- Road or parked (`Trips.mode_at/1`): on the road from `drive_start` (or midnight) read on the wall clock of the start zone, until `drive_end` (or the next midnight) read on the wall clock of the end zone. For a day in one zone this is exactly the comparison ADR 0007 made, so a DST change still needs nothing special.
- The end must come after the start. In one zone that compares the two wall-clock times, as before. On a day that crosses zones it compares the two instants on the day's date (08:00 in `Pacific/Chatham` → 07:50 in `Pacific/Auckland` is 35 minutes of driving, not a negative span). A time skipped or repeated by a DST change resolves as `Trip.departs_at/1` resolves it.
- A border day's documents count as needed until its date is over in the zone it ends in.
- The departure stays in the trip's zone (the origin's); `Trip.departs_at/1` and autostart do not change.
- The editor shows a badge on each day in another zone ("Time zone: Pacific/Chatham") or that crosses ("Crosses time zones: Pacific/Auckland → Pacific/Chatham"). On a crossing day the driving hours name their zone ("08:00 (Pacific/Auckland)–17:30 (Pacific/Chatham)"), and a stay's check-in and check-out name theirs when they differ or the day crosses.
- `contracts/trip.schema.json` becomes 0.4.0 with both day fields optional. The server writes 0.4.0 and still reads 0.3.0: the fields are optional, so a 0.3.0 file means the same under 0.4.0 (every day in the trip's zone), and the owner's existing exports import without an edit.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| A zone per stop, the day following its first and last stop | A rest day has no stops, and a driving day's hours do not belong to a stop; every stop form would ask for a zone to answer a question about the day |
| A blank day zone inherits the previous day's end zone | Moving or deleting a day would silently change the zone of the days after it; "blank means the trip's" keeps each day's meaning where it is |
| Derive the zone from coordinates | Needs a zone-boundary dataset the server does not have; a new dependency for a field the owner can type |
| Read only 0.4.0, as ADR 0008 did | The owner's current export would be refused for a version line, while nothing in it changes meaning |

## Consequences

- A trip that spends several days in another zone sets that zone on each of those days.
- A day that crosses zones twice (out and back the same day) cannot be described; its start and end zones are all it holds.
- While the departure is undecided, a crossing day's "end after start" check uses the zones' offsets of today; a DST change by the trip's date can move that limit by up to an hour (`Day.validate_driving_hours/2`, #135).
- Health board expected state and notification quiet hours keep their own zones; they do not follow the day plan.
