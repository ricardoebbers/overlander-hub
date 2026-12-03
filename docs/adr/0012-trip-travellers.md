# 12. A trip lists its travellers, and a border day checks each one's documents

Date: 2026-12-03

## Status

Accepted (#106). Changes `contracts/trip.schema.json` from 0.4.0 to 0.5.0; the owner confirmed it, with exact (case-sensitive) name matching, before merging.

## Context

A border day's requirement names a document kind, and until now any document of that kind in the trip met it ([ADR 0008](0008-trip-requirements-name-a-border-day.md)): with two people and one passport, the day showed no gap. Documents already say whose they are (`owner`: person, pet or car, and an optional `owner_name`), but the trip did not know who travels, so it could not tell that someone has none.

The owner decided the trip gets a list of travellers, edited on the trip page.

## Decision

- A trip has travellers: each a `type` (person, pet or car: the same list as a document's `owner`) and a `name`. Type and name together do not repeat in a trip, since they are how a document finds its holder. The owner adds and removes them on the trip page, next to the documents; a misspelt name is removed and added again.
- **Which travellers a kind concerns:** the travellers of each holder type the trip's documents of that kind have. "Passaporte" documents are held by persons, so every person on the list needs one, and the pet and the car do not. A kind whose documents are held by persons and the car concerns both.
- **Whose a document is:** a traveller's when its `owner` is their type and its `owner_name` is their name (the same text, after trimming), or when it has no `owner_name` and they are the only traveller of their type. So a trip with one car keeps its unnamed car papers working; once a second car is listed, an unnamed car document can be either and counts for neither, and the day shows both cars until the documents are named.
- **What a border day lacks**, per required kind:
  - no document of the kind at all: `{:missing, kind}`, as before. Nothing says which type it concerns, so it is one gap for the kind, not one per traveller;
  - for each concerned traveller who holds no document of the kind: `{:lacks, kind, traveller}` ("Passaporte: falta para Pessoa Dois");
  - for each document of the kind that expires before the day: `{:expires, document}`, as before. A traveller whose only document expires too early is shown once, by that document, not again as lacking one.
- **No travellers listed:** nothing is concerned, so any document of the kind meets the requirement, exactly as before. Existing trips show no new gaps until their owner lists who travels.
- The health board lists the new gaps with the others; it reads the same function (`Trips.uncovered_requirements/1`).
- `contracts/trip.schema.json` becomes 0.5.0 with an optional top-level `travellers` list of `{type, name}`. The server writes 0.5.0 and still reads 0.4.0 and 0.3.0: without `travellers`, a file means what it meant. A repeated type and name is refused on import, with nothing stored.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| An unnamed document meets every traveller of its type | Two people and one unnamed passport would show no gap: the case this issue is about |
| An unnamed document meets no one | A trip with one car and unnamed car papers would show the car as lacking them, and every existing unnamed document would need a name it never needed |
| Link a document to a traveller by id instead of by name | A new field on the document form and in the contract, and imports would have to resolve ids; holder type and name are already on every document |
| Case-insensitive or fuzzy name matching | A mismatch already shows as a gap naming the traveller, where the owner sees and fixes it; folding text would also hide two travellers who differ only in case |
| One gap per traveller for a kind with no document at all | The trip has no holder type for that kind yet, so it cannot tell whether the kind is for persons, the pet or the car |

## Consequences

- An owner who lists travellers sees gaps for documents whose `owner_name` does not match a traveller's name exactly; renaming either clears them.
- A document whose holder is not on the list (a typo, or someone who no longer travels) covers no one and is not flagged by itself.
- A traveller's name is free text, like a document's `owner_name`; nothing links the two beyond the text.
- Travellers do not appear on the printed itinerary.
