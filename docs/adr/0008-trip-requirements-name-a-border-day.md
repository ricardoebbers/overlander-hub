# 8. A document requirement in the trip export names a border day

Date: 2026-12-03

## Status

Accepted (#86). Changes `contracts/trip.schema.json` from 0.2.0 to 0.3.0; the owner approved it after #110 merged.

## Context

#86 has the owner record the trip's documents and "which document kinds each border day requires", then flags a border day whose required documents are missing or expire before it. The draft schema (0.2.0) planned `requirements` as `{where, document_kind}`, `where` being a country code or a border crossing id. Nothing in the trip stores a country or a crossing id: a border day is a day with `is_border_day`, and its date comes from the departure (AD-10). With `where` the server could not tell which day a requirement applies to, so it could not say whether a document expires before it.

No export carried requirements so far: import refused a file that filled `requirements` or `documents`.

## Decision

- A requirement is `{day, document_kind}`: `day` is the index of a border day, as in `days[].index`; `where` goes away. `requirements` stays a top-level list, as planned.
- Import refuses a requirement whose day is not a border day of the file. Only a border day holds requirements in the editor too, and clearing a day's border mark is refused while it still requires documents.
- `document_kind` and a document's `kind` are free text and match when they are the same text. The editor suggests the kinds already typed.
- `documents` keeps the planned shape (`owner`, `owner_name`, `kind`, `valid_until`, `physical_location`).
- A document that expires before a border day requiring its kind is refused when the owner saves it, but not on import: adding a requirement or moving days afterwards can create that case, the editor shows it, and an export must import back as it was.
- `schema_version` becomes `0.3.0`. The server reads and writes only that version.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Keep `where` and give border days a country | A field nobody asked for, typed twice (day and requirement) and matched by text; a day index already says which day |
| Required kinds inside each day (`days[].required_documents`) | Moves a section the schema already plans; the top-level list with a day index keeps that plan |
| Accept 0.2.0 files as well | No 0.2.0 file holds requirements, but supporting two versions of a draft has no caller; such a file imports once its `schema_version` line reads `0.3.0` |

## Consequences

- A trip file exported before this change is refused with "#/schema_version" until its version line is edited to `0.3.0`; nothing else in it changes meaning.
- A requirement is met by any document of its kind: with two people and one passport, the day shows no gap. Checking a document per person needs people in the trip, which it does not have yet (#106).
