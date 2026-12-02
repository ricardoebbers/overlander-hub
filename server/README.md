# server

Phoenix LiveView app (`:overlander`) with PostgreSQL.

Planned contexts: Trip, Telemetry, Health, Alerts, Media, Accounts, Notifications. Built so far: Accounts, Trips, Telemetry and Health.

## What works today

- MQTT ingest: subscribes to `overlander/v1/+/+` with QoS 1 and a persistent session, so the broker keeps messages while the server is down.
- Every envelope is checked against `../contracts/message.schema.json`. The topic must match the envelope's `device` and `source`.
- Duplicates are dropped by `(device, stream, seq)` (TR-03); `stream` changes when a device is reinstalled.
- `/health` (owner only) shows one tile per source with its main value and age. A stale source turns grey and hides its last value (PL-01).
- Phone feed: `POST /api/overland` takes Overland batches with a revocable ingest token (Bearer header or `?token=`). See `contracts/README.md`.
- Languages: Brazilian Portuguese (default), Spanish and English through Gettext (`priv/gettext`, English msgids). The UI follows the person's choice on `/account`, else the browser's `Accept-Language`. A test fails if a pt_BR or es entry is missing, fuzzy, or has different placeholders.
- Trip admin (`/trips`, owner only): trips with a departure date, time and IANA time zone; days numbered from the departure, so moving it moves every date (AD-10); legs per day and stops per leg with "lat, lon" coordinates (map picking is #39); reorder with ↑/↓ or drag and drop; "Iniciar viagem" / "Encerrar viagem", and a ticker that starts a planned trip at its departure (AD-11).
- Accounts (US-01..US-03, SG-01): no passwords. A person joins through a single-use invite link (72 h) and creates a passkey; after that the passkey signs them in. The owner invites with a template (Esposa, Amigo, Personalizado), edits access profiles, suspends or removes people (their sessions end and open screens disconnect at once), and can issue a link that adds a passkey on a new device.

## Run locally

Needs Elixir 1.20 / OTP 28, PostgreSQL on localhost (`postgres`/`postgres`) and Mosquitto on `localhost:1883`.

```sh
mix setup                       # deps, database, assets
mix overlander.invite_owner     # prints the owner's first invite link (once)
mix phx.server                  # open the link, create a passkey
mix overlander.ingest_token.create iphone iphone-1   # token for Overland
```

Passkeys need a secure origin: `http://localhost:4000` in dev, `https://$PHX_HOST` (or `PUBLIC_URL`) in prod.

Send a reading by hand:

```sh
mosquitto_pub -q 1 -t overlander/v1/dev-hub/obd -m \
  '{"v":1,"source":"obd","device":"dev-hub","ts":"'"$(date -u +%FT%T.000000Z)"'","seq":1,"type":"obd.speed","data":{"speed_kmh":80}}'
```

## Production image

`Dockerfile` builds a release in a Debian image. The build context is the repository root, because the server compiles the shared contract in `contracts/`; `Dockerfile.dockerignore` keeps the context to what the image needs (on Fly, point `[build] ignorefile` at it).

```sh
docker build -f server/Dockerfile -t overlander-server .   # from the repository root
docker run --rm --network host -e DATABASE_URL=... -e SECRET_KEY_BASE=... -e PHX_HOST=... overlander-server /app/bin/migrate
docker run --network host -e DATABASE_URL=... -e SECRET_KEY_BASE=... -e PHX_HOST=... overlander-server
```

`/app/bin/migrate` is the release command (`Overlander.Release.migrate/0`); `/app/bin/server` starts the endpoint. Fly's health check needs no endpoint of its own: `GET /sign-in` with the header `X-Forwarded-Proto: https` answers 200 without a session or the database (without the header, every path redirects to https).

| Variable | Required | Meaning |
| --- | --- | --- |
| `DATABASE_URL` | yes | `ecto://user:pass@host/db` |
| `SECRET_KEY_BASE` | yes | `mix phx.gen.secret` |
| `PHX_HOST` | yes, unless `PUBLIC_URL` | public host name; the app and passkeys use `https://$PHX_HOST` |
| `PUBLIC_URL` | no | full public URL instead of `https://$PHX_HOST`, e.g. `http://localhost:4100` for a local run |
| `PORT` | no (4000) | HTTP port, bound on all IPv6 and IPv4 addresses |
| `ECTO_IPV6`, `MQTT_IPV6` | on Fly | `true` to reach PostgreSQL / Mosquitto by `.internal` names, which resolve to IPv6 only |
| `MQTT_INGEST` | no (`true`) | `false` runs without a broker |
| `MQTT_HOST`, `MQTT_PORT`, `MQTT_CLIENT_ID`, `MQTT_USERNAME`, `MQTT_PASSWORD` | with ingest | broker connection |
| `POOL_SIZE`, `DNS_CLUSTER_QUERY` | no | Ecto pool size; clustering query |

`E2E_IMAGE=overlander-server e2e/run.sh` runs the browser journeys against the image instead of `mix phx.server` (Linux host networking; needs `mix` only to recreate the database). CI builds the image on every PR that touches the server (plain `docker build`, no layer cache), never pushes it, and boots it once against PostgreSQL.

## Checks

```sh
mix test
mix credo --strict
mix format --check-formatted
mix compile --warnings-as-errors
```

## Module map

| Module | Role |
| --- | --- |
| `Overlander.Contracts.Message` | Validates envelopes against the shared JSON Schema |
| `Overlander.Telemetry` | Ingest, dedupe, latest reading per source, PubSub broadcast |
| `Overlander.Telemetry.MqttIngest` | Tortoise311 subscription feeding `Telemetry` |
| `Overlander.Health` | Fresh / stale / never per source |
| `Overlander.Release` | Migrations from the release, without Mix |
| `OverlanderWeb.HealthLive` | Health board |
| `Overlander.Telemetry.Overland`, `IngestTokens` | Phone feed and its tokens |
| `Overlander.Trips` | Trips, days, legs, stops, ordering, state |
| `Overlander.Trips.Autostart` | Starts planned trips at their departure, once a minute |
| `TripLive.Index`, `TripLive.Show` | Trip list and editor |
| `Overlander.Accounts` | People, invites, passkeys, sessions |
| `OverlanderWeb.Locale` | Picks the UI language (plug and LiveView hook) |
| `Overlander.Accounts.WebAuthn` | Passkey ceremonies on top of Wax |
| `OverlanderWeb.UserAuth` | Session cookie, route guards, LiveView hooks |
| `LoginLive`, `InviteLive`, `AccountLive`, `PeopleLive` | Sign-in, invite, own account, owner's people page |

Browser journeys live in `e2e/` (Playwright Test, desktop and phone, passkeys through Chromium's virtual authenticator). `e2e/run.sh` starts a throwaway server (database `overlander_e2e`, port 4100, no MQTT) and runs them; journeys record flipbook steps that `node e2e/support/flipbook.js` stitches into animated PNGs, and the CI comment compares screenshots against the latest `main` build. Unit tests use `Overlander.FakeAuthenticator`, which signs real WebAuthn responses.

`AGENTS.md` is the Phoenix generator's guide for coding agents; kept as-is.
