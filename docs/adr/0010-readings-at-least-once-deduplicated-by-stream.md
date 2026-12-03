# 10. Readings are delivered at least once and deduplicated by `(device, stream, seq)`

Date: 2026-12-03

## Status

Accepted. Recorded after the fact: decided in #2 and built in #3 and #5, with `stream` added to the envelope in commit 70220dc; the phone feed (#7) follows it. [ADR 0004](0004-hub-uplink-over-websocket.md) changed the transport and kept this rule.

## Context

The car is offline for hours at a time, and the hub can lose power at any moment. Readings must not be lost on the way, and the server must not count one reading twice. Exactly-once delivery over a link that drops would need state on both ends that survives crashes in step; resending until acknowledged, and dropping repeats on arrival, needs only a durable outbox on the sender and a unique key on the receiver.

The first key was `(device, seq)`. Running the hub against the server end to end showed its flaw: a reinstalled device, or the spare card, starts again at seq 0, and the server silently dropped all of its new readings as duplicates.

## Decision

- **At least once.** The hub writes every reading to its SQLite outbox, with its seq, in one transaction, and deletes it only after the server has replied that it is stored (`Hub.Queue`, `Hub.Uplink`). Anything sent without a reply is sent again with the same seq.
- **A reading is identified by `(device, stream, seq)`.** `seq` counts up within a stream. `stream` is a random id (`^[a-z0-9]{8,32}$`) that the hub creates together with its local database, so a fresh install or another card starts a new stream. The envelope requires it (`contracts/message.schema.json`, version 1).
- **The server drops repeats.** `readings` has a unique index on `(device, stream, seq)`; an insert that hits it does nothing, and the reply is still `ok`, so the sender deletes it.
- **The phone feed follows the same key.** Overland has no counter and resends a batch until it gets `ok`, so `seq` is the point's timestamp in milliseconds and `stream` is stored with the phone's ingest token.

## Consequences

- No reading is lost while the hub's storage survives, and a crash or power cut resumes from the lowest unacknowledged seq.
- Repeats are normal traffic: after any failure up to a window of readings is sent again (32 by default), and the server absorbs them.
- Nothing may key on `(device, seq)` alone (`CLAUDE.md`, Contracts).
- Readings still in an old card's outbox are lost when the card is replaced, unless that card is read.
- Two phone points in the same millisecond count as one reading.
