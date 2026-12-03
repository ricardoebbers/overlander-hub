# contracts

- `message.schema.json`: the envelope every reading travels in. Version 1.
- `restart.schema.json` and `restart-reply.schema.json`: the server asks the hub to restart one of its own processes, and the hub's answer ([ADR 0023](../docs/adr/0023-restart-a-hub-process-from-the-health-board.md)). Version 1.
- `trip.schema.json`: full-trip import/export, version 0.10.0 ([ADR 0024](../docs/adr/0024-border-waits-from-a-holiday-calendar.md)); the server writes 0.10.0 and still reads 0.9.0, which has no holiday calendar or border day countries, 0.8.0, which has no pet shop contacts either, and 0.7.0, 0.6.0, 0.5.0, 0.4.0 and 0.3.0, which have no roads either (and the 30-day limit), 0.6.0 and older no before-departure list either (0.5.0 no contact places either, 0.4.0 no travellers either, 0.3.0 no day time zones either) and mean the same. Draft, will change while the admin screens get built. Only the server reads it.

Both the hub and the server validate against `message.schema.json`; a change there needs a contract test on both sides.

## Examples (contract tests)

`examples/message/valid/*.json` must be accepted and `examples/message/invalid/*.json` rejected by **both** the hub (`hub/test/hub/contract_examples_test.exs`) and the server (`server/test/overlander/contracts/examples_test.exs`); CI also checks the valid ones with `check-jsonschema`. The same goes for `examples/restart/` against `restart.schema.json` and `examples/restart-reply/` against `restart-reply.schema.json` (`hub/test/hub/restart_test.exs`, `server/test/overlander/contracts/restart_examples_test.exs`). `examples/trip/valid/*.json` must pass the schema and import, `examples/trip/invalid/*.json` must be refused with nothing stored (`server/test/overlander/contracts/trip_examples_test.exs`). `examples/overland/batch.json` is a phone feed batch the server's controller tests replay. A backend change that touches a contract adds examples here instead of screenshots.

## Trip export

`GET /trips/:id/export` (owner only) downloads the trip; the trip list imports a file, or its pasted text (the same 2 MB limit), as a new trip. Import is all or nothing: the schema is checked first, then what the schema cannot say (a known IANA `time_zone`, names up to 120 characters, days numbered 1, 2, 3... in array order), and every row goes in one transaction. The trip comes in planned, without start or end times, whatever `state`, `started_at` and `finished_at` the file has, so an import never becomes a second trip in progress; if its departure has already passed, it waits for "Iniciar viagem" instead of being started by the ticker (AD-11). A day's `lodging` is the stay that starts on it (the candidates compared for it on the server are not exported, #120, nor are the overnight places and limits a split into days is proposed from, #119): check-out is `nights` days later (1 when absent), and two stays of a trip must not share a night; its `booking_url` must be an `http(s)` link. A day's optional `time_zone` is the IANA zone it starts in (unset: the trip's), and its optional `end_time_zone` the one it ends in, on a day that crosses into another zone (unset: the one it starts in); an unknown zone is refused. A day's optional `drive_start` is local to the zone it starts in and `drive_end` to the zone it ends in; the end must come after the start (as instants on the day's date when the zones differ), and the import refuses the file otherwise. A lodging's `check_in` is local to the zone its day ends in, its `check_out` to the zone the check-out day starts in. A contact's optional `location` is where it is (unset: it has no place), and `open_24h` says it never closes (unset: false); `category` includes `hospital`, `charger` and `pet_shop`. `travellers` are who travels (`type` person, pet or car, and `name`; type and name do not repeat in a trip). `documents` are the trip's papers (for a person, the pet or the car); a document is a traveller's when its `owner` is their type and its `owner_name` their name, or it has no `owner_name` and they are the only traveller of that type. A requirement concerns the travellers of each holder type its kind's documents have, and each of them lacking one is a gap; with no travellers, any document of the kind meets it. A requirement names a border day by its `day` index and a document `kind` by the same text, and a requirement on a day that is not a border day is refused. A document that expires before a border day requiring it is imported as it is (the editor flags it). `checklist_templates` holds at most one list, the `before_departure` one: each item has a `label`, a `category` and optionally `done` and a `deadline`, which is due by `until` and, for a window, opens at `from`; each point is an exact `date`, or `days_before` the departure, or `days_before` the trip day whose index is `day` (both points count from the same thing, and `from` is no later than `until`). A `day` that does not exist is refused. A day's optional `roads` are the roads it uses, in order (left out when it has none): each has a `name` and a `state` (`fine`, `attention`, `risk` or `no_recent_data`), and optionally `distance_km`, `dual_carriageway_pct` (0–100), `toll`, `operator`, `surface`, `notes` (up to 500 characters), up to 10 `sources` (only `http(s)` links are imported) and `checked_on` (refused when later than tomorrow). The trip's optional `road_check_days` (1–365, unset: 30) is how many days a road's information counts before the editor asks to check it again. The trip's optional `holidays` are the calendar a border day's expected wait is estimated from (#121): each a `public` holiday or a `school` holiday period of a `country` (free text), with a `name`, from `starts_on` to the optional `ends_on` (unset: that one day; refused when before `starts_on` or more than a year later); `holidays_checked_on` is when the owner last checked it. A day's optional `leaving_country` and `entering_country` are the countries a border day leaves and enters, the same text as a holiday's `country`. The expected waits and the suggested departures are worked out from these and are not exported. The server writes the list's `name` as "Before departure" and does not store the one it reads. The daily lists (`every_day`, `border_day`) come from the server's own templates and their per-day ticks are not exported, like the trip's start and end times ([ADR 0017](../docs/adr/0017-daily-checklist.md)). The trip's history of changes and its undoable removals stay on the server and are not exported; an imported trip starts with one "imported" line ([ADR 0021](../docs/adr/0021-trip-history-and-undoable-removals.md)). What the schema plans but the server does not store (`alert_params`, the other `applies_to` kinds and `auto_check`) makes the import fail when filled in, rather than being dropped without a word.

## Hub uplink (v1)

The hub sends readings over a WebSocket to the server, as pushes on a Phoenix channel ([ADR 0004](../docs/adr/0004-hub-uplink-over-websocket.md)).

| Item | Value |
| --- | --- |
| URL | `wss://<server host>/hub/websocket?vsn=2.0.0` (Phoenix channels protocol v2, JSON) |
| Authentication | the device's ingest token in `Sec-WebSocket-Protocol: phoenix, base64url.bearer.phx.<base64 of the token, no padding>`; refused with 403 if unknown or revoked |
| Channel | `readings` |
| Event | `reading`, payload: one `message.schema.json` envelope, no batching |
| Reply `ok` | stored, or already stored: the hub may delete it |
| Reply `error` with `rejected` | refused for good (breaks the contract, or its `device` is not the token's): the hub deletes it too, and logs it |
| No reply, or any other reply | not stored: the hub sends it again (e.g. `error` with `reason` for a `v` newer than the server knows, so updating the server later loses nothing) |

The envelope's `device` must be the ingest token's device. Frames are limited to 64 KB, so the hub refuses to queue an envelope over 60,000 bytes of JSON (the rest is the channel's framing).

The hub removes a reading from its offline queue only after the reply. Readings leave the queue in `seq` order on one connection. The server drops duplicates by `(device, stream, seq)`.

`stream` is a random id the hub creates together with its local database. Reinstalling a device or swapping in the spare card starts a new stream with `seq` back at 0; keying on `(device, seq)` alone would make the server silently discard that new data as duplicates.

Heartbeat: every 30 s the hub sends `source = "hub"`, `type = "heartbeat"`, `data = {"active_collector": true, "queue_depth": <int>}`.

### Server to hub: restart

The one message the server sends the hub ([ADR 0023](../docs/adr/0023-restart-a-hub-process-from-the-health-board.md)), on the same channel, only to the socket of the device it is for:

| Item | Value |
| --- | --- |
| Event (server → hub) | `restart`, payload `restart.schema.json`: `v` (1), `id` (lowercase UUID), `target` (a source's name as the hub supervises it, or `uplink`) |
| Event (hub → server) | `restart_reply`, payload `restart-reply.schema.json`: `v` (1), the request's `id`, `result` |
| `result` `ok` | the hub had its supervisor stop that process of its own and start it again |
| `result` `unknown_source` | the hub supervises nothing by that name: nothing done |
| `result` `refused` | the request breaks the contract or comes from a newer one: nothing done |
| Server's reply to `restart_reply` | `ok` when stored; `error` with `rejected` when it breaks the contract or answers no open request of the device; the hub ignores both |

A restart never reaches the device behind a source (FD-01): the hub only restarts its own process, which opens the device for reading again as at boot. A request without a usable `id` gets no reply. The server sends at most one request per device and target a minute, only from the owner, only for a yellow or red tile and only while the hub is connected.

## Phone feed

The phone runs Overland (iOS), which posts batches of GeoJSON points to `POST /api/overland` over HTTPS. It authenticates with a revocable per-device ingest token (`mix overlander.ingest_token.create NAME DEVICE`), sent as `Authorization: Bearer <token>` or `?token=<token>`. The server turns each point into one envelope with `source = "iphone"`, `type = "iphone.location"` and `device` taken from the token.

Overland has no counter, and it resends the whole batch until it gets `{"result":"ok"}`. So for this feed:

- `seq` is the point's timestamp in milliseconds since the Unix epoch (UTC). A resent point gets the same `seq` and is dropped as a duplicate. Two points with the same millisecond are the same reading.
- `stream` is a random id stored with the token. A new token (new phone, reinstall) starts a new stream.
- `ts` is that instant in UTC with a trailing `Z`, at millisecond precision.

`data`: `lat`, `lon`, `altitude_m`, `speed_kmh` (left out when the phone does not know it), `accuracy_m` (horizontal), `motion` (list), `battery_pct` (0-100), `battery_state`.
