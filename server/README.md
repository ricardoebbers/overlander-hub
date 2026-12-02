# server

Phoenix LiveView app (`:overlander`) with PostgreSQL.

Planned contexts: Trip, Telemetry, Health, Alerts, Media, Accounts, Notifications. Built so far: Telemetry and Health.

## What works today

- MQTT ingest: subscribes to `overlander/v1/+/+` with QoS 1 and a persistent session, so the broker keeps messages while the server is down.
- Every envelope is checked against `../contracts/message.schema.json`. The topic must match the envelope's `device` and `source`.
- Duplicates are dropped by `(device, stream, seq)` (TR-03); `stream` changes when a device is reinstalled.
- `/health` (dev only for now) shows one tile per source with its main value and age. A stale source turns grey and hides its last value (PL-01).

## Run locally

Needs Elixir 1.20 / OTP 28, PostgreSQL on localhost (`postgres`/`postgres`) and Mosquitto on `localhost:1883`.

```sh
mix setup          # deps, database, assets
mix phx.server     # http://localhost:4000/health
```

Send a reading by hand:

```sh
mosquitto_pub -q 1 -t overlander/v1/dev-hub/obd -m \
  '{"v":1,"source":"obd","device":"dev-hub","ts":"'"$(date -u +%FT%T.000000Z)"'","seq":1,"type":"obd.speed","data":{"speed_kmh":80}}'
```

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
| `OverlanderWeb.HealthLive` | Health board |

`AGENTS.md` is the Phoenix generator's guide for coding agents; kept as-is.
