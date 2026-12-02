# contracts

- `message.schema.json`: the envelope every reading travels in. Version 1.
- `trip.schema.json`: full-trip import/export. Draft, will change while the admin screens get built.

Both the hub and the server validate against these files. A change here needs a contract test on both sides.

## Examples (contract tests)

`examples/message/valid/*.json` must be accepted and `examples/message/invalid/*.json` rejected by **both** the hub (`hub/test/hub/contract_examples_test.exs`) and the server (`server/test/overlander/contracts/examples_test.exs`); CI also checks the valid ones with `check-jsonschema`. `examples/overland/batch.json` is a phone feed batch the server's controller tests replay. A backend change that touches a contract adds examples here instead of screenshots.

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

## Phone feed

The phone runs Overland (iOS), which posts batches of GeoJSON points to `POST /api/overland` over HTTPS. It authenticates with a revocable per-device ingest token (`mix overlander.ingest_token.create NAME DEVICE`), sent as `Authorization: Bearer <token>` or `?token=<token>`. The server turns each point into one envelope with `source = "iphone"`, `type = "iphone.location"` and `device` taken from the token.

Overland has no counter, and it resends the whole batch until it gets `{"result":"ok"}`. So for this feed:

- `seq` is the point's timestamp in milliseconds since the Unix epoch (UTC). A resent point gets the same `seq` and is dropped as a duplicate. Two points with the same millisecond are the same reading.
- `stream` is a random id stored with the token. A new token (new phone, reinstall) starts a new stream.
- `ts` is that instant in UTC with a trailing `Z`, at millisecond precision.

`data`: `lat`, `lon`, `altitude_m`, `speed_kmh` (left out when the phone does not know it), `accuracy_m` (horizontal), `motion` (list), `battery_pct` (0-100), `battery_state`.
