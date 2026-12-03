# Changelog

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [SemVer](https://semver.org/).

## [Unreleased]

### Added

- Leg directions in Google Maps (#115): each leg with two stops or more links to Google Maps driving directions from its first stop to its last, through the others in order, built from the stops' positions (no API key, no request from the server). A leg with more than 5 stops, more than one link takes on a phone, opens in parts that share their boundary stop.
- Architecture overview and failure runbook (#34): `docs/architecture.md` describes the hub, the phone feed, the server and the contracts as they are, with a diagram and the planned parts by issue; `docs/runbook.md` has the symptoms, first checks and fix for each failure the code detects, and lists what the drills (#32) still have to settle. ADRs 0009 (readings delivered at least once, deduplicated by `(device, stream, seq)`) and 0010 (passkeys only) record two decisions made earlier.
- Backup restore check (#132): `scripts/backup-restore-test.sh` decrypts a downloaded backup with the private key (a file or a 1Password reference), restores it into a throwaway PostgreSQL 17 in Docker and prints the newest migration and row counts, leaving nothing behind; CI runs it against a made-up backup.

- Monorepo layout, license, leak guards and draft contracts.
- Server: MQTT ingest validated against the contract, dedupe by `(device, stream, seq)`, health board.
- Hub: supervised sources with fakes, ELM327 decoder, SQLite outbox, MQTT uplink, heartbeat, replay.

- Internationalization: Brazilian Portuguese (default), Spanish and English; language follows the person's choice on `/conta`, else the browser. CI checks that extracted messages are up to date and tests that pt_BR and es are complete.
- PR validation: Playwright journeys whose before × after screenshots and step-by-step flipbooks (animated PNG, no video tooling) are commented on each PR, with full videos and traces as artifacts; contract example corpus shared by hub and server; PR template with a mandatory validation section.
- Trip admin: trips, days, legs and stops with ordering by buttons or drag and drop, departure in the origin's time zone, trip state with automatic start at departure.
- Trip export and import (AD-07): a trip page downloads the whole trip as JSON in `contracts/trip.schema.json`; the trip list imports such a file as a new trip, all or nothing, listing what is wrong when it refuses.
- Trip admin: stops can be placed on a map (Leaflet, OpenStreetMap tiles) by tapping it or dragging the marker, or by an address search through Nominatim that the server rate-limits to one request per second, caches and identifies with the app's name; typing "lat, lon" still works.
- Server production image: multi-stage release Dockerfile, migrations as the release command, IPv6 for the MQTT client on Fly's private network, `PUBLIC_URL` for local runs; CI builds and boots the image on every server PR, and `E2E_IMAGE=… server/e2e/run.sh` runs the browser journeys against it.
- Server on Fly.io: `infra/fly/server.toml` (gru, Managed Postgres, health check on `/sign-in`, migrations as the release command), deploys only from the Fly dashboard's Deploy button; Ecto pool tuned for the Developer plan (connect timeout for auto-pause, staggered connection lifetime).
- Pi provisioning: `make pi HOST=<name>` (Ansible) installs the hub release on Raspberry Pi OS Lite and runs it under systemd with the hardware watchdog, and gives the device its own ingest token from the server, revoking the token of the card it replaces. CI builds the hub release for arm64, checks that it starts on Debian, and publishes it on `hub-v*` tags. The release runs without Erlang distribution.
- Ingest tokens on `/health`: the owner sees every token (name, device, created, last used, revoked) and revokes one without a console.
- Health board status band: green, yellow, red or grey per source and overall, named in words as well as colour, with a one-line reason and the next thing to check for each yellow or red source. The owner says whether the car is driving, parked or at the hotel, and sources that are off on purpose in that state turn grey.
- Alert engine (#24): rules in the database, tuned by the owner on `/alerts` (thresholds, minimum duration, on/off); at most one open alert per rule, not raised again within 30 min unless worse; "Estou bem" and "Resolvido"; road and parked rules follow the days with legs of the trip in progress.
- Notifications (#25): the owner confirms a Pushover key on `/account` with a code sent to it, picks critical alerts and/or warnings and sets quiet hours; each raised alert is delivered through an Oban job queue with retries, warnings wait for the end of quiet hours, and `/alerts` lists the latest notifications and whether they were sent ([ADR 0006](docs/adr/0006-job-queue-oban.md)).
- Daily database backup: the server dumps its database once a day, encrypts it for a certificate whose private key only the owner holds, and keeps it in a Tigris bucket; the restore into a fresh database is documented in `infra/README.md` and run by the test suite ([ADR 0005](docs/adr/0005-database-backup-to-tigris.md)).
- Backup state on `/health` (#76): the latest day backed up, yellow with the error when the day's attempt failed, red when neither today nor yesterday has a backup, grey where backups do not run (dev, test, e2e).
- Old database backups expire (#77): once the day's backup is in the bucket, backups more than `BACKUP_RETENTION_DAYS` days old (90 by default, never less than 30) are deleted, except the 7 newest, which stay however old; only objects named like a backup are ever deleted.
- Hub → server end to end without hardware: `scripts/replay-e2e.sh` plays the made-up trip (`hub/priv/replay/sample.jsonl`) through the hub's outbox and WebSocket to a real server and passes once the health board shows every source fresh; a `replay` CI job runs it when the hub, the server or the contracts change.
- Trip admin (part of #9): a day can be marked as a border day; a day holds the stay that starts on it (name, place on the map, nights, check-in and check-out times, address, phone, booking link, pets, parking), with check-out the given number of nights later, and the editor refuses a stay that shares a night with another (and flags one that a moved day makes overlap); the trip keeps its contacts (insurer, vet, consulate, garage, emergency, other). Booking links must be http(s) and phones become tap-to-call links. Export and import carry all three; a lodging's `nights` is new in `trip.schema.json` (optional, 1 when absent) and its check-in/out times use the departure time's `HH:MM[:SS]` format.
- Trip documents (#86): the owner records the trip's documents (for a person, the pet or the car: kind, holder's name, valid until, where the paper copy is kept) and the document kinds each border day requires. A document that expires before a border day requiring its kind is refused; each border day lists the kinds it has no document for or whose document expires too early (after a requirement is added or a day or the departure moves), and the health board lists such border days still ahead, with a link to the trip. Export and import carry both; `trip.schema.json` is now 0.3.0, where a requirement names its border day by `day` index instead of `where` ([ADR 0008](docs/adr/0008-trip-requirements-name-a-border-day.md)).
- Driving hours (#74): each day of the plan can say when its driving starts and ends (local times in the trip's time zone, both optional); outside them a driving day uses the parked alert rules instead of the road ones, and the trip editor shows "On the road 08:00–17:30" (or "all day") on each day with legs. Export and import carry them as the optional `drive_start` and `drive_end` of a day in `trip.schema.json`, still version 0.2.0 ([ADR 0007](docs/adr/0007-driving-hours-per-day.md)).
- Import by pasting (#127): the trip list's import also takes an export's JSON text pasted into a box, for a phone or a file that only exists as text. A file or pasted text, not both; the same 2 MB limit and the same all-or-nothing checks apply.
- Time zones per day (#125): a day can have its own time zone (blank: the trip's), and a day that crosses into another zone says which one it ends in. Its date and driving start follow the zone it starts in; its driving end and the check-in of its stay, the zone it ends in; road or parked alerts follow them. The trip editor badges each day in another zone or that crosses one, and names the zone of each time where it differs. `trip.schema.json` is now 0.4.0 with optional day `time_zone` and `end_time_zone`; 0.3.0 files still import unchanged ([ADR 0009](docs/adr/0009-a-time-zone-per-day.md), proposed).
- Printed itinerary (#118): printing the trip page from the browser, or saving it as PDF, gives the itinerary instead of the editor: the trip's name and departure, each day with its date, border-day mark, driving hours, legs and stops in order, stay (address, phone, nights, check-in and check-out) and notes, then the contacts grouped by kind with full phone numbers and the documents (kind, holder, valid until, where the paper copy is kept). Buttons, forms, maps and navigation stay off the paper, long words wrap inside the margins on A4 and Letter, and a line says when the page read the trip, in the trip's time zone and the person's language.
- Reader dashboard (#11): everyone lands on a dashboard with the trip in progress (its day, on the road or parked by the plan), a map of the day's route and the last known phone position, the day's legs, and cards for the car, the internet, the power station and the phone. Each reader's access profile is applied on the server: "city only" gets the position and the stops snapped to a 0.1° grid cell (about 11 km) and the stops without names; "30 min behind" and "at the end of the day" see everything (position, route day, cards) as it was then. Live video, the album, chat, the timeline and the ETA against sunset are not part of it yet.
- Telegram notifications (#89): on `/account` a person links a Telegram chat by sending the owner's bot a one-time code (a `t.me` link does it in one tap); the server reads it with `getUpdates` when they press "I sent it". Alerts then reach that chat with the same preferences, quiet hours, retries and delivery log as Pushover. One channel per person (Pushover or Telegram). Offered only when `TELEGRAM_BOT_TOKEN` is set; `infra/README.md` says how to create the bot with BotFather.
- Agent harness: `CLAUDE.md` (rules, commands, definition of done) and project hooks that block writes under `data/`, check real-trip words and run `mix format` after every agent edit.

### Changed

- Notifications for readers (#94): alerts, the only kind of notification so far, are about the car and the hub, so they stay the owner's whatever a reader's access profile allows; a test raises every rule's alert for a reader with the widest profile and a confirmed channel, and none reaches them. Readers get notifications once a kind made for them (such as trip progress) exists.
- Translation files (#130) no longer record line numbers and are sorted by msgid, so moving code leaves them unchanged and strings added on two branches no longer conflict at the end of the file.

- The server deploys to Fly.io on every push to `main` that touches the server and whose CI jobs pass, from a CI job with an app-scoped deploy token that only `main` can use, instead of only when the owner pressed Deploy.
- The hub sends readings to the server over a WebSocket (a Phoenix channel, Slipstream on the hub) authenticated by the device's ingest token, instead of MQTT through Mosquitto; the server acks each reading once it is stored, and revoking a token closes its socket. No broker, no Tailscale and no Tortoise311 any more ([ADR 0004](docs/adr/0004-hub-uplink-over-websocket.md)).
- Secrets have their source of truth in the owner's password manager instead of SOPS-encrypted files in the repo; nothing secret is committed ([ADR 0003](docs/adr/0003-secrets-in-a-password-manager.md)).
- The smallest-change rules are mandatory: every PR lists what it adds with the ladder step it stopped at, including items an issue asked for, and the `pr-body` check fails without it.
- CI runs the hub, server and e2e jobs only when a PR touches their areas; docs-only PRs run the hygiene job alone.
- The server will run on Fly.io instead of a self-managed VPS ([ADR 0002](docs/adr/0002-deploy-on-fly.md)).

- URL paths are in English: `/sign-in`, `/invite/:token`, `/account`, `/health`, `/people`, `/trips`, `/session`.

- The top navigation wraps on narrow screens instead of forcing phones to zoom out.

- Message contract v1 gains a required `stream` field, so a reinstalled device restarting its seq at 0 is not mistaken for duplicates.

- Trip export contract 0.2.0: the departure is a local `departure_date` and `departure_time` with the origin's `time_zone` instead of one `departure_at` instant; days carry `title` and `notes`, legs a required `name` and `notes`, stops `notes`; `started_at` and `finished_at` are kept.

- An imported trip always comes in planned, without start or end times, and a trip whose departure had already passed when it was created waits for "Iniciar viagem" instead of starting on its own, so an import never becomes a second trip in progress.

### Fixed

- Browser tabs end in "· Overlander" instead of the generator's "· Phoenix Framework".
- Address search waits a full second after the previous Nominatim request ends, so a slow connect can no longer bring two requests to Nominatim less than a second apart.
- The health board reloads at most once a second while readings arrive, instead of once per reading (a 1000-point phone batch meant 1000 database reads per open page); the last reading of a burst still shows.
- Clearing the name of a trip, leg, stop or person while editing shows "can't be blank" instead of crashing the page.
- The driving-hours fields appear only when editing a day with legs; on a rest day they did nothing and were not shown.
