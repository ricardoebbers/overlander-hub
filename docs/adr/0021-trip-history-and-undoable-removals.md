# 21. A trip keeps a history of its changes, and a removal keeps what it took away

Date: 2026-12-03

## Status

Accepted (#10, AD-06). The owner was away when this was built and asked that the open questions be decided for them; each decision below is one of those, recorded so it can be revisited.

Amended by #188: the legs an applied split replaces are kept and can be put back, beside the split's own legs.

## Context

The trip is planned over weeks, by one person, on a laptop and a phone. #10 asks for the history of every change (who, when, the previous value) and that deleting archives and can be undone. Import and export are done (#75, AD-07).

Every change to a trip already goes through a handful of functions in `Overlander.Trips`: `add_*`, `update_item/3`, `delete_item/2`, `move_item/3`, `pick_stay_candidate/2`, `apply_day_split/4`, the checklist functions, the split's limits, the trip's own edit, start and finish, and the import. Removing a day already cascades in the database to its legs, stops, stay, requirements, roads and candidates (and deletes its daily ticks), and the before-departure list already has its own remove and restore with `removed_at` ([ADR 0015](0015-before-departure-list.md)).

## Decision

- **One table of changes per trip** (`trip_changes`, `Trips.Change`): when, who (the user of the `Scope`; none for the ticker that starts a trip at its departure, or once the person is removed), what kind of item and its id, what it was called and the number of the day it was on *at the time* (so a line still reads after the item is gone or the days moved), the action, and:
  - for an edit, the previous and new value of each field that changed, as JSON (`diff`); saving a form unchanged writes no line;
  - for a move, the position before and after;
  - for a removal, a **snapshot** of the item with what it held.
- **Actions:** added, edited, moved, removed, put back (restored), picked from the candidates (a stay), trip started and finished, imported (one line on the new trip), and an applied day split (one line with the number of days written, not one per leg it writes). A day shaped by hand that the split replaces ("Replace the days I shaped", #119) also gets one "replaced by the split" line per leg it loses, with the leg's snapshot and its stops, as a removal has (#188); a leg an earlier split wrote counts too, since the owner may have edited it since.
- **Written in the same transaction as the change**, by those functions and only there, so a change is never stored without its line, nor a line without its change. Callers did not change.
- **Not history:** what the routing job writes on legs and overnight places (roads, distance, time), telemetry, the daily checklist's ticks and the ticks of the before-departure list (progress on a list, not a change to the plan; they would bury the edits). Bookkeeping and links (`id`, timestamps, `position` outside a move, parent ids, the candidate a stay was picked from) are left out of a diff.
- **Undo is on removals only** (a leg a split replaced is one), and works by putting the snapshot back: the item and everything it held go in again with their own ids, in their place among their siblings (the others renumbered), in one transaction. A removed day brings back its legs and their stops, its stay, the candidates compared for it, its required documents, its roads and its checklist ticks, and the before-departure items whose deadline counted from it count from it again. A leg a split replaced goes back in its old place on the day (its old number among the legs the day has now, as a removed leg does), and the split's legs stay: nothing is lost, and the owner removes whichever legs they no longer want (each removal undoable in turn). Putting it back instead of the split's legs was not chosen: the split's legs may have been edited since, and taking them away would be a second change the owner did not ask for. The line is marked undone and a new "put back" line is written. A before-departure item's removal is undone through the list's own restore, which now also marks its removal line undone, so the two never disagree.
- **Undo is refused, with a reason, when it cannot be done cleanly**, and nothing is half put back: the day, leg or trip it belonged to is gone (undo that first); the day has another stay now, or the stay would share a night with another; a required document on a day that is no longer a border day; a required document kind or traveller already back; a document that now expires before a border day requiring it; a line already undone, or one that is not a removal.
- **The page:** `/trips/:id/history`, owner only, linked from the trip's header. Newest first, 50 lines at a time with "Show older changes". Each line says in the UI language what was done (a noun such as "Edição"/"Remoção", so no language has to agree a participle with the item), to which item, by whom and when on the trip's clock, and for an edit each field "before → after" with the forms' own field names. A removal has "Undo". The editor's removal confirmations are unchanged. Shared `<.header>`, `<.status>` and button looks (ADR 0014); every control is 44 px on a phone.
- **Not exported:** history stays on the server; the trip export and `trip.schema.json` are unchanged, and an imported trip starts with one "imported" line.
- **Retention:** everything is kept for now; deleting a trip deletes its history with it (`ON DELETE CASCADE`).

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| `archived_at` on every trip table, filtered in every query | Twelve tables and every read (editor, dashboard, Today, alerts' day plan, export, split, nearest help) would have to skip archived rows; one forgotten filter shows a removed day on the dashboard. A snapshot touches only the write path |
| Database triggers writing the history | The user is not known in the database, and a trigger cannot say "the split applied 3 days" or keep a label as the owner reads it |
| Undo for edits and moves too | Not asked; an edit can be typed back from the line's previous value, and undoing an edit under later edits raises conflicts nobody asked to settle |
| Undo of a whole day split | Not asked; the split's review already says what it does to each day, and a day shaped by hand is kept unless the owner says otherwise |
| History in the export | The export is the plan, to move a trip between servers; the history is about this server's edits |

## Consequences

- A function that changes a trip and does not go through `Overlander.Trips` writes no history. New write functions there must record their line (`tracked/2`, `record/4`).
- A snapshot is JSON from the schemas as they are when it is taken (`Ecto.embedded_dump/2`); a later migration that renames or requires a field must handle old snapshots, or undo of removals made before it may fail. Shortcut: snapshots are not migrated, revisit with the first such migration (#187).
- A stay candidate removed on its own and put back no longer marks the stay it was picked from as chosen (the database cleared that link on removal); putting the whole day back keeps it.
- A before-departure item whose deadline changes day shows the deadline kind and days in its line, not which day (the day is a link, left out of diffs).
- The driving hours a split replaced on a day shaped by hand are not in the history (the split's own hours are what the day shows); only the legs are kept (#188). They can be typed back.
- The table grows with every edit; at one person's pace over a trip it stays small. If it ever does not, a retention rule comes with an issue.
