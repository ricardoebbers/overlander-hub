# Failure runbook

What to do when something the system already detects goes wrong. Each entry has the symptoms (what `/health` or a log shows), the first checks and the fix, and links the detailed steps where they already exist. How the parts fit: [architecture](architecture.md).

Entries cover what the code on `main` detects and what the docs already handle. Nothing here has been rehearsed yet: the failure drills (#32) come later, and what they teach goes in [the last section](#to-add-after-the-drills-32).

## Where to look

| Where | What it shows | How |
| --- | --- | --- |
| `/health` (owner only) | One tile per source (green, yellow, red, grey, with a reason and the next thing to check), the database backup's state, the ingest tokens with when each was last used | the server's web page |
| `/alerts` (owner only) | Open alerts and the latest notifications with their status (Sent, Queued, Not sent, Failed) | the server's web page |
| Server log | Ingest, backups, alerts, notifications, deploys | `fly logs -a overlander-hub` |
| Hub log | Server connection, uplink, sources | on the Pi: `journalctl -u hub` and `systemctl status hub`, over SSH from a laptop on the same network (`ssh <user>@pi4-a.local`). The release has no remote console (`bin/hub remote` does not work). |
| Deploys | Each deploy and its outcome | the `deploy` job of the `ci` workflow on `main` in GitHub Actions; `fly releases -a overlander-hub` |

The board's texts are quoted here in English; it shows them in the person's language (pt_BR by default).

Stale limits per source (`server/config/config.exs`): car hub 90 s, Starlink 30 s, power station 90 s, OBD 10 s, motion sensor 10 s, phone 300 s, cabin camera 60 s, outside cameras 900 s. A source turns yellow past its limit and red past 5 times it (the car hub after 7.5 min, the phone after 25 min).

## Index

| Symptom | Entry |
| --- | --- |
| Car tiles yellow or red with "The car hub is not sending" | [The car hub is silent](#the-car-hub-is-silent) |
| One source yellow or red, the car hub green | [One source is late or stopped](#one-source-is-late-or-stopped) |
| Car tiles grey, "Never seen" | [Car sources never seen](#car-sources-never-seen) |
| Phone tile yellow or red | [The phone is silent](#the-phone-is-silent) |
| Hub log: `no ingest token` or `upgrade_failure` with 403 | [The hub cannot connect: token](#the-hub-cannot-connect-token) |
| Hub log: `reading rejected for good` | [Readings rejected for good](#readings-rejected-for-good) |
| Server log: `reading kept on the hub` | [The hub is newer than the server](#the-hub-is-newer-than-the-server) |
| Car hub headline (outbox depth) high | [Backlog after an outage](#backlog-after-an-outage) |
| Hub restarting, Pi rebooting | [The hub process or the Pi restarts](#the-hub-process-or-the-pi-restarts) |
| `deploy` job red, or the app broken after a deploy | [A deploy failed or broke the app](#a-deploy-failed-or-broke-the-app) |
| Pages fail or hang, `DBConnection` errors | [The database is unreachable](#the-database-is-unreachable) |
| Notification "Failed" on `/alerts` | [A notification was not delivered](#a-notification-was-not-delivered) |
| Backup line grey, yellow or red | [Database backups](#database-backups) |

## Sources on the health board

The board already says, for each yellow or red tile, the reason and the next thing to check. The owner's "The car is" choice (driving, parked, hotel) turns sources that are off on purpose grey; which ones is a guess until #81, so a grey tile while parked or at the hotel is not proof that the source works.

### The car hub is silent

**Symptoms.** The car hub tile is yellow ("Later than usual") or red ("Stopped sending"); every car source that is late shows "The car hub is not sending" and "Check the car hub first." The phone may still be green: it does not go through the hub.

**First checks.**

1. Is the car's internet up (Starlink powered, sky clear, the Pi on its network)? The board says "Check the hub's power and the car's internet connection."
2. On `/health`, the hub's ingest token: revoked? The hub uses it once per connection, so "last used" is when it last connected; after an outage, a recent time shows the hub got back in.
3. On the Pi, if reachable: `systemctl status hub`, then `journalctl -u hub -n 200`. Look for `server: disconnected (…)`, `server: channel closed (…)` and `uplink: publish failed (…)`, which repeat with the backoff (up to 30 s) while the server is unreachable.

**Fix.** With no link, nothing is lost: readings wait in the outbox and drain in order when the link comes back ([Backlog after an outage](#backlog-after-an-outage)). A token problem is in [The hub cannot connect: token](#the-hub-cannot-connect-token); a stopped service in [The hub process or the Pi restarts](#the-hub-process-or-the-pi-restarts). At a lodging with the hub off on purpose, set "The car is" to "At the hotel" and the hub turns grey.

A server deploy closes the hub's socket for a few seconds: `server: disconnected` followed by `server: connected` is normal then.

### One source is late or stopped

**Symptoms.** One car source is yellow or red with "Later than usual" or "Stopped sending" while the car hub is green.

**First checks.** The tile's next step (adapter plugged in and ignition on for OBD, power station on and near the hub, Starlink powered with a clear view, the camera's or sensor's cable). Then the hub log for that source: `source <name>: reading rejected: …` means the hub refused what the source produced.

**Fix.** Restore the device's power or connection. A source whose readings the hub refuses has a bug: they are dropped and never reach the outbox. A source whose device is fine but whose reader on the hub is stuck: press "Restart on the car hub" on its tile; the hub restarts its own reader (never the device) and within a minute the tile says whether a fresh reading came back ([ADR 0023](adr/0023-restart-a-hub-process-from-the-health-board.md)). The same button on the car hub's tile restarts the hub's uplink, while the hub is still connected. If the board says the hub is not connected, or the source does not come back, restart the hub service (`systemctl restart hub`), which keeps the outbox.

### Car sources never seen

**Symptoms.** Starlink, power station, OBD, motion sensor and camera tiles are grey with "Never seen", and the band is green as long as the car hub reports.

**Cause.** Expected on `main`: the production hub release configures no sources yet, so the Pi sends only its heartbeat. The drivers are planned: #14, #15, #16, #23, #31, #17. In development, `iex -S mix` in `hub/` runs fake sources ([`hub/README.md`](../hub/README.md#run)).

### The phone is silent

**Symptoms.** The phone tile is yellow or red: no location for more than 5 minutes, red after 25. The board says "Open Overland on the phone and check that it is tracking and has signal."

**First checks.**

1. On the phone: Overland tracking, signal, battery.
2. On `/health`, the phone's ingest token: revoked? "last used" is updated on every batch the server accepts.
3. `fly logs -a overlander-hub`: each accepted batch logs `overland: <device> sent N points (…)`. A refused token gets a 401 with `missing, invalid or revoked ingest token`, so the log shows `POST /api/overland` followed by `Sent 401`, and no `overland:` line.
4. Points skipped one by one log `overland: skipped point <i> from <device>: <reason>`; the batch is still accepted.

**Fix.** Overland resends a batch until the server accepts it, so points recorded offline arrive later. A revoked or lost token needs a new one for the phone: [`infra/README.md`, Secrets](../infra/README.md#secrets) says how to create it and point Overland at it. The procedure has not been rehearsed yet (see [the drills](#to-add-after-the-drills-32), "phone lost").

## Hub and uplink

### The hub cannot connect: token

**Symptoms.** The car hub tile goes yellow, then red. On the Pi:

- the service does not start, and `systemctl status hub` says it failed to load the environment file `/etc/hub/token.env`; or, outside systemd, the log says `server: no ingest token (HUB_INGEST_TOKEN), not connecting`, followed by `uplink: publish failed (:not_joined)` again and again;
- or `server: disconnected ({:error, {:upgrade_failure, %{status_code: 403, …}}})` repeating: the server refuses the token as unknown or revoked. `/health` shows the token as revoked, or does not list it.

**Fix.** Delete `/etc/hub/token.env` on the Pi if it is there, then run `make pi` from the laptop: it creates a new token for the device on the server, revokes the device's other tokens and restarts the hub ([`infra/README.md`, The Pi](../infra/README.md#the-pi)). The outbox is kept, so whatever it holds goes out once the hub connects.

### Readings rejected for good

**Symptoms.** Hub log: `server: reading rejected for good, dropping it: …`; server log: `hub <device>: reading rejected: …`. **These readings are deleted from the outbox and lost**, by design, so that one bad reading cannot block the ones behind it.

**First checks.** The reason in the log:

- `{:not_from_device, …}`: the envelope's `device` is not the token's device. On the Pi the device id is the host name, unless a run of `make pi` overrode it with `-e hub_device=…` after the token was created (a token is created only when the Pi has none).
- `{:invalid_envelope, …}` or `{:bad_timestamp, …}`: the hub sent something the contract refuses, a bug on one side.

**Fix.** For a device mismatch, stop the hub (`systemctl stop hub`) to stop the losses, delete `/etc/hub/token.env` and run `make pi` again with the device id it should have, so the new token names it. For a contract error, fix the side that breaks [`contracts/message.schema.json`](../contracts/message.schema.json) and add the case to `contracts/examples/`.

### The hub is newer than the server

**Symptoms.** Server log: `hub <device>: reading kept on the hub: {:newer_contract, N}`; hub log: `uplink: publish failed (…)` again and again; the outbox grows and nothing behind that reading is stored.

**Cause.** The hub's envelopes carry a contract version (`v`) the deployed server does not know yet, e.g. a hub release installed before the server that goes with it was deployed.

**Fix.** Deploy the server that knows that version (or install the previous hub release: `make pi HOST=… VERSION=hub-vX.Y.Z`, [`infra/README.md`](../infra/README.md#the-pi)). Nothing is lost: the hub keeps the readings and sends them once the server takes them.

### Backlog after an outage

**Symptoms.** The car hub tile's headline (the outbox depth from the heartbeat) is high and falling after the link came back; other tiles catch up as the backlog drains.

**Fix.** None needed: the uplink sends up to 32 readings ahead of the server's replies, and the hub README measures about two minutes for a 10-hour backlog over a Starlink-like latency ([`hub/README.md`, Uplink](../hub/README.md#uplink)). If the depth does not fall, look for one of the entries above in the hub log.

### The hub process or the Pi restarts

**Symptoms.** Gaps in the car hub tile; `journalctl -u hub` shows the service starting again, or the Pi's uptime is short.

**What already happens.** systemd restarts the hub 5 s after it stops for any reason, and the hardware watchdog reboots a Pi that hangs for 15 s ([`infra/README.md`, The Pi](../infra/README.md#the-pi)). The outbox is SQLite with `synchronous=FULL`, so a committed reading survives a power cut, and sending resumes from the lowest unacknowledged seq.

**First checks.** `journalctl -u hub -b -1` for the boot before a reboot, if the journal is kept across boots; repeated crashes of one source show as that source's errors before the restart. A Pi that never comes back needs a reinstall: [`infra/README.md`, Reinstall from zero](../infra/README.md#the-pi). The new card starts a new `stream`; readings still in the old card's outbox are lost unless that card is read.

## Server

### A deploy failed or broke the app

**Symptoms.** The `deploy` job on `main` is red, or the app misbehaves right after a deploy.

**First checks.** The `deploy` job's log; `fly releases -a overlander-hub`; `fly logs -a overlander-hub` around the release command (`/app/bin/migrate`).

**Fix.** All in [`infra/README.md`, Server on Fly.io](../infra/README.md#server-on-flyio):

- **Roll back** by redeploying the previous release's image. Migrations are not rolled back; a release that needs a down migration is fixed forward.
- **Two machines** after a first deploy: keep one (`fly scale count 1 -a overlander-hub`), since the trip autostart ticker must not run twice.
- **Deploy token expired or revoked**: every deploy fails until `FLY_API_TOKEN` is replaced ([Secrets](../infra/README.md#secrets)).
- **A secret missing**: the release raises at boot on a missing `DATABASE_URL`, `SECRET_KEY_BASE` or `PHX_HOST`; restore them from the password manager ([Secrets](../infra/README.md#secrets)).

### The database is unreachable

**Symptoms.** Pages fail or take up to 30 s; `fly logs` shows `DBConnection.ConnectionError`, `alerts skipped a <source> reading: …`, `trip autostart skipped a tick: …`; the next backup attempt fails with a `pg_dump` error. The hub logs `server: channel closed` or `uplink: publish failed ({:ack_timeout, …})` and keeps its readings. Fly's health check stays green: `GET /sign-in` does not use the database.

**Cause.** Fly Managed Postgres on the Developer plan has maintenance at any time, and pauses after 15 minutes without connections, taking up to 25 s to wake ([ADR 0002](adr/0002-deploy-on-fly.md)). The app keeps its pool connected and waits up to 30 s for a connection (`server/config/runtime.exs`), so a pause should only follow a time when the app itself was stopped.

**Fix.** Wait a minute and reload; the hub resends what was not acknowledged and Overland resends its batches, so no reading is lost. If the errors go on, check the cluster's state on its page in the Fly dashboard. A cluster that is lost is rebuilt from a backup: [`infra/README.md`, Restore into a fresh database](../infra/README.md#database-backups).

### A notification was not delivered

**Symptoms.** On `/alerts`, a notification is "Failed", or stays "Queued".

**First checks.** The error next to it:

- `Pushover unreachable`: Pushover or the network was down for all 10 attempts (about 20 minutes). It shows "Queued" until the last attempt fails.
- `PUSHOVER_APP_TOKEN is not set`: the app has no Pushover token; `/account` also says "Pushover is not set up on this server yet."
- Any other text is what Pushover answered when it refused the request; it is not repeated.

"Not sent" is not a failure: the alert was answered, the person removed their key, or a later raise of the same alert carried it.

**Fix.** Set or regenerate the Pushover application token ([`infra/README.md`, Secrets](../infra/README.md#secrets)); for a refused request, check the person's key on `/account` (remove it and confirm it again). An alert still bad after the retries is raised again 30 minutes later, which queues a new delivery.

### Database backups

The backup line on `/health` and the log lines are described in [`infra/README.md`, Database backups](../infra/README.md#database-backups), with the fixes. In short:

| `/health` | Log | What to do |
| --- | --- | --- |
| Grey, "not set up on this server" | — | Expected in dev, test and e2e. Production always runs the backup ticker, so missing settings show as yellow instead. |
| Grey, "checking the bucket" | — | The first attempt since a restart is running; wait a minute. |
| Yellow, "the last attempt failed", with the error | `database backup failed: …` | Retried every hour. `settings missing: …` while `fly secrets list` shows them deployed: the bucket's variables did not reach the machine, set them again by hand (step 4 of "Set up once"). The bucket answering an error: its keys. `pg_dump` older than the server: the image's client version. |
| Red, "none for more than a day" | as above | Neither today nor yesterday has a backup; fix the error above the same day. |
| (unchanged) | `database backup expiry failed: …`, `retention of N days is under the minimum` | `BACKUP_RETENTION_DAYS` is not a positive whole number, or under 30; see "Retention". |

After a deploy that adds a migration, and now and then, check that a backup restores with `scripts/backup-restore-test.sh` (see "Check that a backup restores"). To bring the data back, see "Restore into a fresh database". Losing the backup private key makes every backup made for it unreadable ([ADR 0003](adr/0003-secrets-in-a-password-manager.md)).

## To add after the drills (#32)

The drills provoke each failure below on purpose and check the expected behaviour. None has run yet, so this runbook has no tried procedure for them. After each drill, write what was seen and what fixed it into an entry above, or a new one, and remove it from this list.

| Drill | What exists today | Not known until the drill |
| --- | --- | --- |
| No Starlink | [The car hub is silent](#the-car-hub-is-silent), [Backlog after an outage](#backlog-after-an-outage) | How long a real outage takes to drain over Starlink; whether the SD card keeps up |
| Pi crash | [The hub process or the Pi restarts](#the-hub-process-or-the-pi-restarts) | The watchdog and systemd restart on the real Pi in the car; whether a power cut leaves a gap in seq |
| Server down | [The database is unreachable](#the-database-is-unreachable), [A deploy failed](#a-deploy-failed-or-broke-the-app) | Restarting the app and restoring it from nothing (`infra/README.md`) end to end |
| Dashcam refusing the Pi | nothing: the dashcam integration is #31 | Everything |
| Bluetooth off | nothing: the BLE drivers are #15 and #16 | How a missing adapter shows on the board and in the log |
| OBD silent | [One source is late or stopped](#one-source-is-late-or-stopped) (OBD is a fake today) | The real adapter's behaviour with the ignition off |
| Phone lost | Revoking its token on `/health` | Giving the new phone a token in production: `mix overlander.ingest_token.create` needs Mix, which the release lacks; `/app/bin/ingest_token <device>` creates and prints one (revoking the device's other tokens) but was written for the Pi and has not been tried for the phone. Adding a passkey on the new phone with the owner's device link |
| Full reinstall | [`infra/README.md`, Reinstall from zero](../infra/README.md#the-pi) | The whole procedure from a blank card on the road, with the laptop as the only tool |
