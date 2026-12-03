# 7. Driving hours per day in the trip plan and its export

Date: 2026-12-03

## Status

Accepted (#74). The owner approved the consequences below (#108).

## Context

Alerts pick road or parked rules from the day plan (`Overlander.Trips.mode_at/1`). A day with legs counted as road all day, nights included, so parked-only rules stayed off on every driving day.

## Decision

- A day gets two optional local times in the trip's time zone, `drive_start` and `drive_end` (end after start, same day). On a day with legs the car is on the road from `drive_start` (or midnight) until `drive_end` (or the end of the day), and parked otherwise. A day with legs and no hours stays on the road all day, so existing plans keep their meaning; a day without legs stays parked whatever its hours. Hours are compared as wall-clock times, so a DST change needs nothing special.
- `contracts/trip.schema.json` gains both as optional day fields (`HH:MM[:SS]`, like `departure_time`). The version stays 0.2.0: files without them are unchanged, and bumping it would refuse every export made so far. Only the server reads this schema.

## Consequences

- Driving past midnight cannot be planned: the end must come after the start on the same day.
- The health board's expected state stays a choice the owner makes on `/health`; it does not follow these hours.
