# contracts

- `message.schema.json`: the envelope every reading travels in. Version 1.
- `trip.schema.json`: full-trip import/export. Draft, will change while the admin screens get built.

Both the hub and the server validate against these files. A change here needs a contract test on both sides.
