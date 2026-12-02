# contracts

- `message.schema.json`: the envelope every reading travels in. Version 1.
- `trip.schema.json`: full-trip import/export. Draft, will change while the admin screens get built.

Both the hub and the server validate against these files. A change here needs a contract test on both sides.

## MQTT transport (v1)

| Item | Value |
| --- | --- |
| Topic | `overlander/v1/<device>/<source>` |
| Payload | One `message.schema.json` envelope, UTF-8 JSON, no batching |
| QoS | 1 |
| Retain | false |
| Client id (hub) | `hub-<device>` |

`<device>` and `<source>` in the topic must match the envelope's `device` and `source`; the server rejects a message where they differ.

The hub removes a message from its offline queue only after the broker's PUBACK. Messages leave the queue in `seq` order. The server drops duplicates by `(device, stream, seq)`.

`stream` is a random id the hub creates together with its local database. Reinstalling a device or swapping in the spare card starts a new stream with `seq` back at 0; keying on `(device, seq)` alone would make the server silently discard that new data as duplicates.

Heartbeat: every 30 s the hub sends `source = "hub"`, `type = "heartbeat"`, `data = {"active_collector": true, "queue_depth": <int>}`.
