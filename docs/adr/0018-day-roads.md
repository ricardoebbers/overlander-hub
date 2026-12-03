# 18. The roads of each day, filled in by the owner, checked again after a limit

Date: 2026-12-03

## Status

Accepted (#122); the open choices were settled for the owner by the coordinator. Changes `contracts/trip.schema.json` from 0.7.0 to 0.8.0.

## Context

The owner is retiring a separate planner where each day had a road-by-road list: name or number, distance, share of dual carriageway, toll, operator, surface, a state, a note, where the information came from and when it was checked. In Overlander that only fits in a day's free-text notes, so the risky stretches cannot be seen at a glance, nor how old the information is. There is no source of road conditions the server could read on its own for every country on the route, and the owner trusts different sources per country.

## Decision

- **A day lists its roads, in order,** each one filled in by the owner: name or number (required), distance in km, share of dual carriageway (0–100 %), toll, operator and surface (free text), a state, a note of up to 500 characters, up to 10 source links (http or https only, as a lodging's booking link) and the date it was checked (not later than tomorrow, so a typo in the year cannot hide a road forever). Roads are added, edited, removed and reordered on the trip page like stops (↑/↓ or drag). Removing the day removes its roads.
- **States** are `fine`, `attention`, `risk` and `no_recent_data`, shown with the shared `<.status>` (green, yellow, red, grey outline) and in words. A new road starts as "no recent data" and checked today, since the owner usually adds it right after reading the sources.
- **The day shows its worst state** ("Roads: risk"), ranking risk, then attention, then no recent data, then fine: knowing nothing is worse than knowing it is fine.
- **Check again:** the trip has `road_check_days` (1–365, 30 by default). A road checked longer ago than that, or never, is flagged "Check again" on the trip page and in the printout. A month by default because information read while planning weeks ahead should be asked about again close to the day, while a road checked on the way keeps counting for the rest of a long trip; the owner changes it on the trip form.
- **The reminder the day before** is a line at the top of the trip page on the day before a day with roads to check ("Tomorrow is Day 3: 2 roads to check again"), linking to that day. It counts the roads that will be past the limit on that day, so one that turns stale overnight is not missed. "Today" is the date in the trip's time zone, as for the before-departure list, and the page works it out again at midnight with the same timer.
- **Contract 0.8.0:** a day has optional `roads` (in order; left out when empty), each with a required `name` and `state` and the optional fields above (`distance_km`, `dual_carriageway_pct`, `toll`, `operator`, `surface`, `notes`, `sources`, `checked_on`); the trip has an optional `road_check_days` (unset: 30). 0.7.0 and older files have no roads and still read the same.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| An automatic feed of road conditions | Out of scope for the issue; no source covers every country, and the owner picks the ones they trust |
| A push notification (Pushover or Telegram) the day before | Needs a daily scheduler, a new kind of delivery with its own dedupe, a preference and messages in three languages: a mechanism of its own, left for a follow-up issue |
| Reminders as items of the before-departure list | Those are things the owner typed, ticks and removes; a road to check is worked out from the road's date and would need items the owner cannot edit |
| Surface, toll or operator as fixed lists | A translated list in the contract that nothing sorts or colours by; free text keeps what the old planner had |
| "Check again" counting as "no recent data" for the day's worst state | Mixes what the sources said with how old it is; the two are shown side by side instead |

## Consequences

- Prefilling a day's roads from its route (#112) and colouring the trip map by state (#114) can build on these rows.
- The reminder reaches the owner only when they open the trip page; a push reminder is a follow-up.
