# Architecture

How the parts fit together on `main` today, and which parts are still planned. Details live where the code does: [`hub/README.md`](../hub/README.md), [`server/README.md`](../server/README.md), [`contracts/README.md`](../contracts/README.md), [`infra/README.md`](../infra/README.md) and the [ADRs](adr/). When something breaks, see the [failure runbook](runbook.md).

## The picture

Solid lines exist on `main`; dashed lines are planned, with their issue.

```mermaid
flowchart LR
  subgraph car["Car"]
    direction TB
    drivers["Real sources: OBD #16, Bluetti #15,<br/>Starlink #14, IMU #23, dashcam #31"]
    fakes["Fake sources and replay<br/>(dev, CI)"]
    runner["Hub.Source.Runner<br/>one per source"]
    outbox[("SQLite outbox<br/>Hub.Queue")]
    uplink["Hub.Uplink +<br/>Hub.Publisher.Channel"]
    drivers -.-> runner
    fakes --> runner
    runner --> outbox
    outbox --> uplink
  end

  phone["iPhone<br/>Overland app"]

  subgraph fly["Fly.io"]
    direction TB
    socket["HubSocket /<br/>ReadingsChannel"]
    overland["POST /api/overland"]
    telemetry["Overlander.Telemetry<br/>validate, dedupe, store"]
    pg[("Managed Postgres")]
    pubsub(["PubSub"])
    health["/health"]
    dashboard["/ dashboard<br/>access profile applied"]
    alerts["Alerts.Evaluator"]
    notify["Notifications<br/>(Oban)"]
    backup["Overlander.Backup"]
    trips["/trips, /people,<br/>/account, /alerts"]
    socket --> telemetry
    overland --> telemetry
    telemetry --> pg
    telemetry --> pubsub
    pubsub --> health
    pubsub --> alerts
    alerts --> notify
    trips --> pg
    dashboard --> pg
    backup --> pg
  end

  uplink -->|"WebSocket over TLS,<br/>ingest token"| socket
  phone -->|"HTTPS batches,<br/>ingest token"| overland
  notify --> pushover["Pushover, Telegram"]
  notify -.-> other["e-mail #92, web push #90,<br/>SMS #93"]
  backup --> tigris[("Tigris bucket<br/>encrypted dumps")]
  trips --> osrm["OSRM demo server<br/>road between stops (Oban)"]
  trips --> overpass["Overpass API<br/>towns and lodgings (plan)"]
  browser["Browser<br/>(owner and readers)"] --> health
  browser --> dashboard
  browser --> trips
  uplink -.->|"video #17, #47"| fly
```

## Car: the hub

An Elixir OTP release (`hub/`) that runs on a Raspberry Pi under systemd, installed by `make pi` ([`infra/README.md`](../infra/README.md#the-pi)).

- **Sources.** One supervised `Hub.Source.Runner` per source, each polling a module that implements `Hub.Source`. Every source has a deterministic fake (`Hub.Sources.Fake.*`), and `Hub.Replay` plays a recorded JSONL file instead of the configured sources. Development runs the four fakes. **The production release configures no sources yet**: on the Pi the hub sends only its own heartbeat until the drivers land (planned below).
- **Outbox.** Every reading becomes a contract envelope (`Hub.Message`, validated against `contracts/message.schema.json` compiled into the hub) and is written to SQLite (`Hub.Store`, WAL with `synchronous=FULL`) together with its seq in one transaction (`Hub.Queue`, `Hub.Seq`). The database also holds the `stream` id, created with it.
- **Uplink.** `Hub.Uplink` drains the outbox in seq order over one WebSocket (`Hub.Publisher.Channel`, Slipstream) with up to 32 messages awaiting the server's reply, and deletes a reading only after the reply ([ADR 0004](adr/0004-hub-uplink-over-websocket.md)). Failures back off from 0.5 s to 30 s. Details and measurements: [hub README, Uplink](../hub/README.md#uplink).
- **Heartbeat.** Every 30 s `Hub.Heartbeat` queues a `hub` / `heartbeat` reading with the outbox depth.
- **Health.** `Hub.Health` keeps each source's status, the uplink's and the server connection's. The production release runs without Erlang distribution, so on the Pi this state cannot be queried; the log (`journalctl -u hub`) shows the same events.
- **Supervision.** `Hub.Pipeline` is `rest_for_one`: a store restart restarts everything after it; a publisher restart restarts only the uplink, while sources keep filling the outbox. systemd restarts the release 5 s after it stops, and the hardware watchdog reboots a Pi that hangs for 15 s. From the health board the owner can ask the hub to restart one source's runner or the uplink, over the same channel (`Hub.Restart`, [ADR 0023](adr/0023-restart-a-hub-process-from-the-health-board.md)); the hub only restarts its own process.

## Phone: the location feed

The phone runs Overland (iOS), which posts batches of GeoJSON points to `POST /api/overland` with its own ingest token and resends a batch until the server answers `{"result":"ok"}`. The server turns each point into an envelope (`Overlander.Telemetry.Overland`): `seq` is the point's timestamp in milliseconds, `stream` belongs to the token. A point that can never be stored is skipped and logged, so one bad point does not make the phone retry forever. Contract: [`contracts/README.md`, Phone feed](../contracts/README.md#phone-feed).

## Server

A Phoenix LiveView app (`server/`, `:overlander`) on one Fly.io machine with Fly Managed Postgres ([ADR 0002](adr/0002-deploy-on-fly.md)). Module map: [`server/README.md`](../server/README.md#module-map).

- **Ingest.** The hub connects to `/hub/websocket` (`OverlanderWeb.HubSocket`) with its ingest token; an unknown or revoked token gets 403 before the upgrade. Each `reading` push on the `readings` channel is validated against the shared schema, must name the token's device, and is stored before the reply goes out. Readings are unique by `(device, stream, seq)`, so a resent reading is answered `ok` and not stored twice ([ADR 0010](adr/0010-readings-at-least-once-deduplicated-by-stream.md)). The phone feed goes through the same `Overlander.Telemetry.ingest/1`. A new reading is broadcast on PubSub.
- **Ingest tokens.** One revocable token per device; the server keeps only its hash. `make pi` creates the Pi's through `/app/bin/ingest_token` and revokes the device's older ones; the owner lists and revokes tokens on `/health`, and revoking closes the device's open socket.
- **Health board** (`/health`, owner only). One tile per source from the latest stored reading: green while fresh, yellow when stale, red when silent for 5 times its stale limit, grey when never seen or off on purpose in the state the owner says the car is in (driving, parked, hotel). Below the band: the database backup's state, border days ahead that lack documents, and the ingest tokens. The page reloads at most once a second while readings arrive.
- **Alerts** (`/alerts`, owner only). `Overlander.Alerts.Evaluator` subscribes to new readings, outside the ingest path, and checks them against rules stored in the database (thresholds, minimum duration, road or parked from the trip in progress, [ADR 0007](adr/0007-driving-hours-per-day.md)).
- **Notifications.** A raised alert queues one delivery per person in an Oban job ([ADR 0006](adr/0006-job-queue-oban.md)); `Overlander.Notifications.Deliver` sends it through the person's first channel (Pushover or Telegram, in the order they choose), retries outages, respects quiet hours, and logs the outcome that `/alerts` lists. Only the owner receives alerts; a critical one that the first channel does not deliver, or that is not answered in the owner's time, falls back to the next channel ([ADR 0022](adr/0022-critical-alerts-fall-back-to-the-next-channel.md)).
- **Trips** (`/trips`, owner only). Trips, days, legs, stops, lodgings, contacts (placed, and the nearest found on the road, [ADR 0013](adr/0013-contact-places.md)), travellers, documents and border-day requirements (checked per traveller, [ADR 0012](adr/0012-trip-travellers.md)), a to-do list before departure whose deadlines follow the departure and the days ([ADR 0015](adr/0015-before-departure-list.md)), and the roads each day uses with their state, checked again after a limit the owner sets ([ADR 0018](adr/0018-day-roads.md)), and each border day's expected wait from a holiday calendar the owner keeps, with quieter departures suggested ([ADR 0024](adr/0024-border-waits-from-a-holiday-calendar.md)). The trip map shows the stored places as layers and colours the route by day, road state or toll ([ADR 0020](adr/0020-trip-map-layers.md)). `/today` (owner only) shows the current trip's day, what needs attention and a daily checklist from the code's templates whose fuel, power-station and phone items tick themselves from fresh readings ([ADR 0017](adr/0017-daily-checklist.md)); `Overlander.Trips.Autostart` starts a planned trip at its departure, once a minute. A trip exports to and imports from `contracts/trip.schema.json` ([ADR 0008](adr/0008-trip-requirements-name-a-border-day.md)). Stops are placed on an OpenStreetMap map or found through Nominatim (`Overlander.Trips.PlaceSearch`, at most one request per second, cached). When a leg's stops change, an Oban job (`Overlander.Trips.RouteLeg`, queue `routes`) asks the public OSRM demo server (`Overlander.Trips.RoadRoute`, car profile, at most one request per second, never twice for the same stops) for the road between them and stores it on the leg; the editor's and the dashboard's maps draw it for everyone, and straight lines until it is known or while OSRM is down (retried over about two weeks). `/trips/plan` plans a trip from an origin and a destination ([ADR 0025](adr/0025-plan-a-trip-from-origin-and-destination.md)): `Overlander.Trips.Planner` asks the same OSRM process for up to three routes with their steps, keeps the one with the most motorway, toll or national-highway road among those at most 20% slower than the fastest, finds the towns along it and their lodgings through the Overpass API (`Overlander.Trips.Overpass`, one query at a time, cached, `OVERPASS_URL`), and picks the nights with the existing day split; nothing is stored until the owner saves, and then the trip, its overnight places with their stretch of the road and its days are written in one transaction. Each night of a trip, planned or built by hand, looks up the stays and help around the place its day ends at through the same Overpass process, stored only as the candidates and contacts the owner ticks; Booking.com and Airbnb are only linked, with the night's town, dates and travellers (#204).
- **Accounts.** No passwords: single-use invite links and passkeys ([ADR 0011](adr/0011-passkeys-only.md)). The owner invites people and manages their access profiles on `/people`. People who are not the owner see the dashboard on `/` and `/account`; readers are a shortlist the owner approved, so the dashboard is live and exact for everyone (#153). The UI speaks pt_BR (default), es and en through Gettext.
- **Backups.** `Overlander.Backup` (production only) checks once an hour that the bucket has today's (UTC) encrypted `pg_dump`, makes it if not, and expires old ones ([ADR 0005](adr/0005-database-backup-to-tigris.md)). The restore and the restore check are in [`infra/README.md`](../infra/README.md#database-backups).
- **Deploy.** CI deploys every push to `main` that touches the server's area once its jobs pass; Fly runs `/app/bin/migrate` as the release command and switches traffic once `GET /sign-in` answers 200. That check needs neither a session nor the database. See [`infra/README.md`](../infra/README.md#server-on-flyio).

## Contracts

[`contracts/`](../contracts/README.md) holds the JSON Schemas both sides validate against:

- `message.schema.json`: the envelope every reading travels in, compiled into the hub (`Hub.Message`) and the server (`Overlander.Contracts.Message`). A change needs tests on both sides in the same PR.
- `trip.schema.json`: the trip export, read only by the server.
- `examples/`: valid and invalid examples that the hub's and the server's test suites both run, plus an Overland batch for the phone feed.

## Planned

Not on `main` yet. Each line is an open issue, not a description of existing code.

| Part | Issues |
| --- | --- |
| Real source drivers on the hub (Python drivers in `drivers/` as ports) | #14 Starlink, #15 Bluetti, #16 OBD, #23 motion sensor, #31 dashcam |
| Live cabin video | #17, spike #47 |
| Collector failover between the Pi and the MacBook | #28 |
| Pi hardening and device setup | #64 read-only system, #65 devices and networks, #22 hardware unknowns |
| Which sources are off when parked or at the hotel (guessed today) | #81 |
| What readers may receive beyond the dashboard; ETA against sunset | #94, #107 |
| More notification channels | #92 e-mail, #90 web push, #93 SMS or call |
| Trip planning: time zones per day, maps, roads, directions, printing, entry rules | #125, #104, #105, #112–#124, #126 |
| Album, chat | #27, #26 |
| Post-trip data retention | #36 |
| Custom domain | #61 |
| Failure drills before the trip | #32 |
