# 15. The trip's "before departure" list, with deadlines that follow the plan

Date: 2026-12-03

## Status

Accepted (#116); the open decision was settled for the owner by the coordinator: the list lands on its own first, and #29 reuses it for the daily and border-day lists. Changes `contracts/trip.schema.json` from 0.6.0 to 0.7.0. The consequence about #29 is amended by [ADR 0017](0017-daily-checklist.md): the daily lists share the table but not the contract.

## Context

Weeks before leaving there is a lot to arrange: documents and insurance, the car, the pet, bookings, and checks before a given stretch. The owner wants one list where each item's deadline follows the departure date and the trip's days. The schema already planned `checklist_templates` with `applies_to: before_departure`, but an item had only a `label` (and #29's `auto_check`), and import refused the section because no screen stored it.

Days are numbered by position and their dates are derived from the departure (AD-10). Other trip children that name a day (a requirement, a lodging) belong to it and go when it is removed.

## Decision

- **One list per trip,** the `before_departure` one, edited on the trip page below the days. An item has a text, a category (free text, suggested from the ones already typed, like a document kind) and an optional deadline. It can be ticked, edited and removed.
- **A deadline** is a point, or a window between two points that count from the same thing:
  - an exact date;
  - `n` days before the departure;
  - `n` days before a given trip day.

  Relative deadlines are stored as the rule, never as a date, so moving the departure, adding, moving or removing days moves them.
- **A day is referred to by its id**, not its number, so an item keeps following "the border day" when an earlier day is added or removed. Removing the day itself sets the reference to null (`ON DELETE SET NULL`): the item stays, says its day was removed, and asks to pick another. In the export the day is its index, as for requirements; an item whose day was removed exports without a deadline, since nothing is left to count from.
- **Order:** overdue items, then those due within 7 days, then the later ones, each by deadline; then those without a date (no deadline, departure undecided, day removed); done items last. "Today" is the date in the trip's time zone. The list says "n of m done" and can hide done items (not remembered between visits).
- **Removing is undoable:** a removed item gets `removed_at` and waits under "Removed", from where it is restored as it was. Removed items do not count and are not exported. This is the list's own archive; #10 (history and undo for the whole trip) has none to reuse yet.
- **Contract 0.7.0:** an item has a required `category`, an optional `deadline` (`until`, and `from` for a window; each point an exact `date`, or `days_before` with an optional `day` index, unset meaning the departure) and an optional `done`. The server writes the list as one template named "Before departure" and does not store the name it reads. Import refuses, with nothing stored: a second `before_departure` template, other `applies_to` kinds and `auto_check` (not stored yet, #29), a `day` that does not exist, and a window whose `from` counts from something else than its `until` or opens after it. 0.6.0 and older files have no list and still read the same.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Refer to a day by its number | Removing an earlier day would silently move the item to another day |
| Delete the item with its day, as requirements are | The issue asks that such an item is shown, not lost |
| A window between points of different kinds (a date to days before departure) | No one asked for it; the contract shape (`from`, `until`) allows it later without a new version |
| Category as a fixed list | A translated list in the contract for grouping nobody sorts by; free text with suggestions is how document kinds work |
| Overdue items on the health board or in notifications | Left out by the issue until the owner asks |

## Consequences

- #29 adds the other lists (and `auto_check`) to the same table and contract section.
- Removed items stay in the database until the trip is gone; there is no purge.
- The printed itinerary does not include the list.
