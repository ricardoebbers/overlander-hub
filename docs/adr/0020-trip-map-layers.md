# 20. The trip map shows stored places as layers, colours the route by day, road state or toll, and jumps to parts between border days

Date: 2026-12-03

## Status

Accepted (#123); the open choices were settled for the owner by the coordinator, who was asked to decide them. Changes `contracts/trip.schema.json` from 0.8.0 to 0.9.0.

## Context

The owner is retiring a separate planner whose map showed vets, garages, hospitals, chargers, supermarkets and pet shops along the route, and coloured the route by road state or toll. Overlander's trip map (#114) showed only the days. The places are already on the trip: contacts with a place (#117, [ADR 0013](0013-contact-places.md)) and the supermarkets near each candidate stay (#120). A day's roads (#122, [ADR 0018](0018-day-roads.md)) have a state and a toll but no line of their own: roads are typed in, not drawn. Days have no country yet (#126).

## Decision

- **Layers are the places stored on the trip**, never a live search of a places service: one layer per contact kind that has a placed contact, and "Supermarkets near stays". Chargers and pet shops are contact kinds, so they are layers like the others. A day's supermarkets are those of the candidate its stay was picked from, else those of every candidate compared for it; the same supermarket near two candidates of a day is one place.
- **Pet shops are a new contact kind, `pet_shop`.** There was nowhere else to store one: a vet is not a pet shop, and "other" cannot be told apart from other places. The contract becomes 0.9.0 (the `category` enum gains `pet_shop`); the server still reads 0.8.0 and older, which have no pet shops.
- **Every layer starts off** on each visit, so the day map stays readable; the owner turns layers on with checkboxes under the map. The choice lasts while the page is open (edits and arriving roads keep it) and is not saved across reloads.
- **A place is a circle with its kind's icon**, under the route's lines, stops and markers, so it never hides a stop or takes its tap; its checkbox shows the same marker and says the kind in words with a count ("Vet (2)"). Places do not move the view and stay out of the tab order, like the days' markers: the contacts and candidates sections list them for the keyboard.
- **The route is coloured by day** (as before), **by road state** or **by toll**, chosen in a list. Each day's whole route takes one look, because roads have no geometry: by state, the day's worst state (`Road.worst/1`): fine green and solid, attention amber and dashed, risk red and dash-dot, no recent data or no roads grey and dotted; by toll, a day where a road has its toll filled in is blue and solid, one without is dashed, one without roads grey and dotted. The dashes keep the meaning without colour; the colours are the theme's status tokens ([ADR 0014](0014-day-and-night-looks-on-daisyui.md)), so they hold by night. The legend under the map says each look in words and says how the day's look is chosen.
- **Jump to** the whole trip, a day, or a part of the trip, from one list above the map ("Whole trip" stays as a button too, to come back after panning). A part runs from one border day to the next, the border day belonging to both since it crosses ("Part 1: Days 1–4", "Part 2: Days 4–7"). A border day on the first or the last day starts or ends the trip rather than a part of its own, and a trip that does not split in two (no border day in between) has no parts. The list says that parts get country names once days know their country (#126).

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Search a places service (Overpass, Google Places) for vets or supermarkets along the route | Out of scope for the issue; the owner keeps the places they trust on the trip |
| Pet shops as "other" contacts, or found by their name | Not told apart from any other place; the name is the owner's free text |
| Saving the layers and colouring per person, or in the address | A setting with a migration, or URL handling, for a choice made in a second; the issue does not ask for it |
| Colouring each road on its own stretch | Roads have no line; matching a road's name to a stretch of the OSRM route is guesswork |
| Treating "no", "none", "0" in the toll text as no toll | Guessing at free text in three languages; the legend says a filled-in toll counts |
| Parts named by country now | Days do not know their country until #126 |
| Separate buttons per part next to "Whole trip" | A long trip has many parts and days; one list holds them all and is one control on a phone |

## Consequences

- A toll field filled in with "none" counts as a toll; the owner leaves it empty instead. If that bites, a yes/no toll on the road is a contract change of its own.
- When #126 gives days a country, the parts take its name and may split at a country change rather than at border days.
- On the whole-trip zoom, places near a stay sit under its numbered marker; zooming in or picking the day separates them.
