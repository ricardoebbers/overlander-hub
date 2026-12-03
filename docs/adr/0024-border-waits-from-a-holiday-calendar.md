# 24. A border day's expected wait comes from a holiday calendar the owner keeps, by a simple rule

Date: 2026-12-03

## Status

Proposed (#121). The owner was asleep when this was built and asked that the open questions be decided for them; **the rule below is provisional and is the owner's to confirm or change**. Changes `contracts/trip.schema.json` from 0.9.0 to 0.10.0.

## Context

The owner is retiring a separate planner that estimated how busy each border crossing would be. #121 asks that each border day show an expected wait with the reasons (weekday, a public holiday or long weekend in either country, school holidays), from a calendar of public and school holidays per country that the owner keeps on the trip, labelled as an estimate with the date the calendar was checked; that moving the departure or the days update every estimate; and that Overlander suggest the nearest departures, earlier and later, whose border days avoid the busy days, saying what each changes.

Days have no country yet (#126 will give a border day the country it enters and leaves, from rules in the code). The issue leaves one decision to the owner: the rule that turns the weekday and the holidays into a wait.

## Decision

- **The calendar is per trip** (`trip_holidays`, `Trips.Holiday`): each entry is a public holiday or a school-holiday period, of a country the owner names as free text, from a date to an optional end date (blank: that one day; at most a year), with a name. The trip has one `holidays_checked_on` date for the whole calendar. It is edited on the trip page; nothing is looked up in an outside service.
- **A border day names the countries it leaves and enters** (`leaving_country`, `entering_country` on the day, free text, both optional), in the day's form, with the calendar's countries suggested (a `datalist`) so both are typed the same way. A holiday counts for a border day when its country is the same text as one the day names. A day that names no country counts only its weekday, and says so. *These two fields are a stopgap: #126 gives a border day its country from the rules in the code, and should replace them (and migrate what the owner typed).*
- **The rule** (`Trips.BorderWait.estimate/3`, a pure function), on the border day's date (the date in the zone the day starts in, ADR 0009):
  - a border day starts as a **short** wait;
  - a **Friday, Sunday or Monday**, or the **day before or after a public holiday** in either country, makes it **medium**;
  - a **public holiday** in either country, or a **long weekend** around one (three days off or more in a row, counting that country's weekends and public holidays, with at least one holiday among them), makes it **long**;
  - **school holidays** in either country raise it **one step**, up to long.
  The wait is the highest any reason gives, then the school step. Every reason that applied is listed under the wait, so a reader can tell which one decided it.
- **Shown** on each border day's card as the shared `<.status>` (short green, medium yellow, long red, each with its icon and the words "Short wait" / "Medium wait" / "Long wait"), the countries, the reasons, and "Estimate · holiday calendar checked on <date>" (or "not checked yet"), linking to "How this is estimated", a short text with the rule above, on the page's "Border waits" section. The printed itinerary has the same line. Nothing is stored: the wait is worked out from the departure, the day's position and the calendar each time the page is drawn, so moving the departure or the days moves it.
- **Suggestions** (`BorderWait.suggestions/2`): for a planned trip with a departure date and border days, the page looks up to **30 days earlier** (not before today) **and later** for the departure whose border days have the lowest total (short 0, medium 1, long 2), and shows the nearest one on each side when it is quieter than now, with each border day's date and wait before → after. "Quieter" is the total, so when no date makes every border day short, the best reachable one is shown. Nothing changes until the owner edits the departure.
- **History** (ADR 0021): adding, editing and removing a calendar entry, the checked date and the day's countries are lines of the trip's history like any edit, and a removed entry can be put back.
- **Export** (`trip.schema.json` 0.10.0): the trip carries `holidays` (each `country`, `kind` `public` or `school`, `name`, `starts_on`, optional `ends_on`) and `holidays_checked_on`, and a day its optional `leaving_country` and `entering_country`. They are the owner's work, like the roads, so a trip moved between servers keeps them. The server still reads 0.9.0 and older, which have none of them and mean the same (no calendar, no countries).

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| A wait in minutes | Nothing measured to base minutes on; three words say as much and do not look more precise than they are |
| Points per reason added up | Harder to explain in one paragraph and to check by hand; the highest reason plus a school step reads the same way the retired planner was described |
| Holidays from an outside calendar service | The issue says nothing comes from outside unless the owner decides; no service covers every country's school holidays |
| A country on every day now | #126 decides where a day's country comes from (rules in the code); two free-text fields on the border day are the least to undo |
| Suggest moving single days too | Not asked beyond "the departure or the days"; moving a day shifts the rest of the plan (stays, roads), which the owner judges better by hand |
| Calendar not exported | The export is how a trip moves between servers; losing an owner-kept calendar on the way would be a silent loss |

## Consequences

- The estimate is only as good as the calendar: a country typed differently on the day and in the calendar does not match (the suggestions in the form make that less likely).
- A border day that crosses at night belongs to the day's date in the zone it starts in.
- When the owner changes the rule, only `BorderWait.estimate/3`, its tests and the "How this is estimated" text change.
- #126 should replace `leaving_country`/`entering_country` with the day's country from its rules and keep the calendar keyed by the same names.
