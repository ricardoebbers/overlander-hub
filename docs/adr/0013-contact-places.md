# 13. A trip contact can have a place, to find the nearest help on the road

Date: 2026-12-03

## Status

Accepted (#117); decided by the coordinator for the owner, who delegated it. Changes `contracts/trip.schema.json` from 0.5.0 to 0.6.0.

## Context

When the pet is sick, the car breaks down or someone needs a hospital, the owner wants the closest vet, garage or hospital among the trip's contacts, with a phone number to tap. Contacts had a city and a country but no position, so nothing could say which is closest.

## Decision

- A contact may have a place (`lat`, `lon`), picked like a stop or a lodging: on the map, by address search, or typed as "lat, lon". Clearing the field removes it. It may also be marked open 24 h.
- Two more contact kinds: `hospital` and `charger`.
- On a trip in progress, the trip page's contacts section orders the contacts of a chosen kind (all by default) by straight-line (haversine) distance from the phone's latest `iphone` reading, when it is at most 30 minutes old; otherwise from the closest of today's stops; and says which. Contacts without a place come after the placed ones, by city. With neither a recent position nor stops today, every contact is listed by city. Only the owner sees it, as with contacts today.
- `contracts/trip.schema.json` becomes 0.6.0: a contact gains an optional `location` (the same point as a stop's) and an optional `open_24h` boolean, and `category` gains `hospital` and `charger`. The server writes 0.6.0 and still reads 0.5.0, 0.4.0 and 0.3.0: without these fields a contact has no place and is not open 24 h.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Road distance | Needs a routing service, which is #107 / #112; a straight line is enough to pick the closest few |
| A separate "nearest help" page | A new route and screen for what the contacts section already lists; the trip page is where the owner keeps them |
| Updating the order live as new positions arrive | The order is computed when the page opens or the kind changes; the text says how old the position is |

## Consequences

- A position up to 30 minutes old can be off by the distance driven since; the page says how old it is.
- The stops fallback uses the day on today's date in the trip's zone, like the dashboard, so around midnight in another zone it may pick the neighbouring day.
- Followers see none of this; whether they should belongs to #11 and #94.
