# 23. The owner restarts a stuck hub process from the health board, over the hub's own channel

Date: 2026-12-03

## Status

Accepted (#82); the open choices were settled for the owner by the coordinator, who was asked to decide them. Adds two contracts, `contracts/restart.schema.json` and `contracts/restart-reply.schema.json`, and a server-to-hub message to the uplink of [ADR 0004](0004-hub-uplink-over-websocket.md). `contracts/message.schema.json` is unchanged.

## Context

The hub restarts a crashed source process on its own (one supervised `Hub.Source.Runner` per source) and Slipstream reconnects the uplink on its own. What neither covers is a process that is alive but stuck: a reader waiting forever on a serial port, an uplink wedged in a state it does not leave. Today the only way out is restarting the whole hub service in the car. Until now the uplink only carried readings from the hub to the server, plus the server's acknowledgement of each (ADR 0004), so the server could not ask the hub anything.

FD-01 holds whatever is built: nothing the server sends may change the car, the power station or the cameras.

## Decision

- **The request travels on the existing socket.** The server pushes a `restart` event on the hub's `readings` channel, payload `{"v": 1, "id": <uuid>, "target": <name>}`; the hub answers with a `restart_reply` push, `{"v": 1, "id": <uuid>, "result": "ok" | "unknown_source" | "refused"}`. No second socket, port or token: the ingest token already identifies the device, and only that device's socket gets the request. Phoenix has no reply to a server push, hence a push back; the server's reply to that push means nothing to the hub.
- **Two schema files, not a new kind in `message.schema.json`.** A request is not a reading: it has no `seq`, `stream` or `ts`, is never queued in the outbox and is never stored as telemetry. Putting it in the envelope would loosen the envelope's required fields for every reading. Each side validates what it receives and what it builds against the file for that direction; both run the corpus in `contracts/examples/restart*/`.
- **What a target is.** For a tile of a source that comes through the hub, the name the hub supervises its runner under (its `source_id`, e.g. `obd`), and `uplink` for the hub's own tile, whose heartbeat travels through `Hub.Uplink`. The phone's tile has no button: it does not come through the hub. The WebSocket client (`Hub.Publisher.Channel`) is not a target: the request arrives over it, so it is working, and when it is not, no request can arrive and Slipstream reconnects on its own.
- **How the hub restarts it.** `Hub.Restart` validates the request, looks the name up among the children of `Hub.Source.Supervisor` (or `Hub.Uplink`), kills that process and waits for it to go down; its own supervisor starts it again as after any crash, within its usual restart limits, so a restart can never leave a child stopped. Killed, not shut down: a stuck process may not answer a shutdown. Any other name, including the hub's other processes (store, health, heartbeat), is `unknown_source` and nothing happens; a request that breaks the contract or comes from a newer `v` is `refused`.
- **Why this cannot reach a device (FD-01).** `Hub.Restart` only looks up and kills processes in the hub's own supervision tree. It never calls a source module or a driver, and the request carries no command or data for one: the schema allows three keys and a name pattern. A restarted runner calls its source's `init/1` again, which opens the device for reading as at boot. A restarted uplink re-sends from the lowest unacknowledged seq, which loses nothing (ADR 0010); the outbox is untouched.
- **Who and when.** Only the owner (`Scope.owner?/1`, checked in `Overlander.Health.request_restart/3`, behind the owner-only `/health`). Only for a tile that is yellow or red, checked again on the server. At most one request per device and target per minute, so a double click is one restart. Only while the hub is connected: each joined channel registers under its device in `Overlander.HubChannels` (a `Registry`); with none, the board says the hub is not connected and nothing is stored or sent. The device is that of the tile's latest reading.
- **Whether it came back.** The tile shows "restart asked", then the hub's reply, then whether the source came back: a reading taken after the request that reached the server within a minute and was fresh then by the tile's own limit (`Health.tile/3`). After a minute without one: "no fresh reading within a minute". Without a reply within the minute: "the hub did not answer".
- **The record.** Each request is a row of `hub_restart_requests`: device, tile, target, who asked, when, the hub's reply and when it came. The health board lists the latest five under the tiles. Nothing is exported.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| A second socket or channel for commands | Another endpoint and token check for one message; the readings channel already is the device's authenticated link |
| A new kind in `message.schema.json` | A request is not a reading; the envelope's required `seq`, `stream` and `ts` would have to become optional for everyone |
| The hub's reply as a reading through the outbox | It would wait behind a backlog, the very thing a stuck uplink causes, and become the hub tile's latest reading |
| `Supervisor.terminate_child/2` then `restart_child/2` | If the restart failed, the child would stay stopped until the hub restarts; killing lets the supervisor retry and escalate as it does after a crash |
| Restarting the WebSocket client too | The request arrives over it; a broken one cannot be asked, and it reconnects on its own |
| Tracking presence with `Phoenix.Presence` | A `Registry` answers "is this device's channel open on this server" with no extra process per hub; the server runs on one machine |

## Consequences

- The owner can unstick a hub source or the uplink from anywhere, and sees within a minute whether it helped.
- A request reaches only hubs connected to the machine the owner's page runs on. The server is one machine (ADR 0002); a second machine would need a cluster-wide lookup.
- Hub and server must agree on `restart.schema.json` and `restart-reply.schema.json`. A hub with an older contract answers a newer request with `refused`, which the board shows.
- "Came back" compares the hub's reading time with the server's clock, as the tiles already do; a hub clock running behind can make a quick comeback look late.
- Two tabs pressing the same button in the same instant can both get through the once-a-minute check; a second restart is harmless.
- The hub's supervisors count a requested restart like a crash: `Hub.Source.Supervisor` allows 10 a minute; `Hub.Pipeline`, where the uplink lives, 3 in 5 seconds, far above one a minute.
