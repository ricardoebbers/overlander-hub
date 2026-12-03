# 17. The daily checklist comes from the code's templates; only its ticks are stored, per day, and not exported

Date: 2026-12-03

## Status

Accepted (#29); the open questions were settled for the owner by the coordinator, who asked for each decision to be recorded in the PR. Amends the last consequence of [ADR 0015](0015-before-departure-list.md) ("#29 adds the other lists and `auto_check` to the same table and contract section"). `contracts/trip.schema.json` keeps version 0.7.0; only a description changes.

## Context

#29 asks for an owner "Today" page and a daily checklist "generated from templates (border days get border items)" whose "measurable items tick themselves". ADR 0015 built the trip's "before departure" list so that #29 could reuse its table (`trip_checklist_items`) and its contract section (`checklist_templates`, with `applies_to` `every_day`, `border_day` and `evening` and an `auto_check` metric already planned).

The questions left open: where the templates live (the database, editable, or the code), what is stored for a day, whether the daily lists travel in the export, and which items can measure themselves with what the server receives today (`contracts/message.schema.json`: the hub's `obd`, `bluetti`, `starlink`, `imu` readings and the phone's position and battery).

## Decision

- **The templates are in the code** (`ChecklistItem.daily_templates/2`): every day's items, the pet's item only when the trip lists a pet, and on a border day four more (documents at hand, car insurance for the next country, food that may not cross, money for tolls). Labels and categories are English msgids, translated when shown.
- **A tick is a row of the same table**, `applies_to` `every_day` or `border_day`, `day_id` the day it was ticked on, `label` the template's English text; one row per day and label (a partial unique index), written as an upsert. An item without a row is not done. Ticks are per day; the before-departure list is untouched (the trip's `checklist_items` only reads `before_departure` rows).
- **Removing a day removes its ticks** in the same transaction; the foreign key still only clears `day_id` for the before-departure items that count from it (ADR 0015).
- **Not exported, not imported.** A tick is the record of a trip in progress, like `started_at`, which import drops anyway (an import is always planned). The templates are the server's, so a file has nothing to carry; `every_day`, `border_day` and `evening` templates and `auto_check` are still refused on import.
- **Three items tick themselves**, each from a number the server already receives and judges fresh (`Health.tile/3`, the same limit as the health board): the tank at least half full (`obd` `fuel_pct` ≥ 50), the power station at least 80 % charged (`bluetti` `soc_pct` ≥ 80) and the phone at least 80 % charged (`iphone` `battery_pct` ≥ 80). The measure is read live, never stored, and only for today: a past day shows its hand ticks. A measured item that meets its minimum is ticked and cannot be unticked; one that does not, or has no fresh reading, can be ticked by hand.
- **"Today"** is the date in the zone today's day starts in, as the dashboard reads it (`Dashboard.zone_at/2`). The page is about the trip in progress, else the planned trip that departs first.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Templates in the database, edited on a screen | Nobody asked to edit them; a screen, a schema section and an import path for a list of eleven lines |
| Materialise each day's items as rows when the page opens | Writes on a read, rows for days nobody opened, and a label change in the code would leave old rows behind either way |
| Store the measured ticks | Needs a write on every reading or page view; the live reading already says it, and the hand tick covers the rest |
| Export the ticks (a `day` and `done` per item) | A contract change for progress state the import would have to drop, as it drops the trip's start and end |
| Measure the car's 12 V battery, Starlink or the hub | Voltage while driving does not say the battery's charge; "connected" is the health board's job, not a morning check |
| The `evening` list | Not in the issue's text; the template shape takes it later without a migration |

## Consequences

- Changing a template's English text leaves the ticks of the old text unread (they stay in the table, invisible); a day's list shows the new text unticked.
- Readings that arrive while the page is open tick or untick measured items at once; a reading that goes stale stops counting at the next minute's reload.
- The trip export carries the before-departure list only, as before.
