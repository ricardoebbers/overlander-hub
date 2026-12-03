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
- **How the hub restarts it.** `Hub.Restart` validates the request and asks the process's own supervisor (`Hub.Source.Supervisor` for the runner `{Hub.Source.Runner, name}`, `Hub.Pipeline` for `Hub.Uplink`) to stop it and start it again (`Supervisor.terminate_child/2`, `Supervisor.restart_child/2`). Neither process traps exits, so a stuck one stops at once. Unlike a kill, this does not count towards the supervisor's crash limit: a few restarts on top of a flapping source's own crashes can never push `Hub.Source.Supervisor` past its 10 restarts a minute and take every source and the connection down with it. Starting again cannot fail: neither `init/1` does work that can (a runner opens its source on its first poll). Any other name, including the hub's other processes (store, health, heartbeat), is `unknown_source` and nothing happens; a request that breaks the contract or comes from a newer `v` is `refused`. The name `uplink` is the uplink, so no source may take it; a source configured under another name than its source id (`:name`, or `Hub.Replay`'s `replay`) answers `unknown_source` to its tile's button.
- **Why this cannot reach a device (FD-01).** `Hub.Restart` only looks up and kills processes in the hub's own supervision tree. It never calls a source module or a driver, and the request carries no command or data for one: the schema allows three keys and a name pattern. A restarted runner calls its source's `init/1` again, which opens the device for reading as at boot. A restarted uplink re-sends from the lowest unacknowledged seq, which loses nothing (ADR 0010); the outbox is untouched.
- **Who and when.** Only the owner (`Scope.owner?/1`, checked in `Overlander.Health.request_restart/3`, behind the owner-only `/health`). Only for a tile that is yellow or red, checked again on the server. At most one request per device and target per minute, so a double click is one restart. Only while the hub is connected: each joined channel registers under its device in `Overlander.HubChannels` (a `Registry`) with the time it joined; with none, the board says the hub is not connected and nothing is stored or sent. The request goes only to the channel that joined last, since after a reconnect the old one can linger until its socket times out. The device is that of the tile's latest reading.
- **Whether it came back.** The tile shows "restart asked", then the hub's reply, then whether the source came back: one of its readings reached the server within a minute after the request (server clock) and was fresh on arrival by the tile's own limit (`stale_after/1`). A backlog of old readings arriving after an uplink restart is not fresh, so it does not count. After a minute without one: "no fresh reading within a minute". Without a reply within the minute: "the hub did not answer".
- **The record.** Each request is a row of `hub_restart_requests`: device, tile, target, who asked, when, the hub's reply and when it came. The health board lists every request of the last five minutes, and at least the five latest, under the tiles; a tile shows its own latest request of those five minutes. Nothing is exported.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| A second socket or channel for commands | Another endpoint and token check for one message; the readings channel already is the device's authenticated link |
| A new kind in `message.schema.json` | A request is not a reading; the envelope's required `seq`, `stream` and `ts` would have to become optional for everyone |
| The hub's reply as a reading through the outbox | It would wait behind a backlog, the very thing a stuck uplink causes, and become the hub tile's latest reading |
| Killing the process and letting the supervisor restart it as after a crash | Each kill counts towards the supervisor's crash limit; with a flapping source, restarts from the board could take every source and the connection down |
| Restarting the WebSocket client too | The request arrives over it; a broken one cannot be asked, and it reconnects on its own |
| Tracking presence with `Phoenix.Presence` | A `Registry` answers "is this device's channel open on this server" with no extra process per hub; the server runs on one machine |

## Consequences

- The owner can unstick a hub source or the uplink from anywhere, and sees within a minute whether it helped.
- A request reaches only hubs connected to the machine the owner's page runs on. The server is one machine (ADR 0002); a second machine would need a cluster-wide lookup.
- Hub and server must agree on `restart.schema.json` and `restart-reply.schema.json`. A hub with an older contract answers a newer request with `refused`, which the board shows.
- "Came back" takes arrival on the server's clock; freshness on arrival compares it with the hub's reading time, as the tiles already do, so a hub clock far off shows there as it does on the tiles.
- The once-a-minute check and the record are taken under a PostgreSQL advisory lock per device and target, so two tabs pressing the same button in the same instant send one restart.
- A requested restart does not count as a crash for the hub's supervisors.
