# overlander-hub

Live telemetry, alerts and a daily checklist for a long road trip by car.

A small computer in the car reads the vehicle (OBD), the cabin camera, the Starlink dish, the portable power station and a motion sensor. It forwards everything to a server, which works out whether things look normal, warns the people who signed up, and serves a dashboard for both the driver and anyone following along.

> Status: early development. Working today: the in-car hub with simulated sources, an offline queue and a WebSocket uplink; the server's telemetry ingest, health board, passkey accounts, phone location feed, trip admin and alert engine. Real hardware drivers, notifications and the reader dashboard are next.

[![ci](https://github.com/ricardoebbers/overlander-hub/actions/workflows/ci.yml/badge.svg)](https://github.com/ricardoebbers/overlander-hub/actions/workflows/ci.yml)

## Layout

| Folder | Contents |
| --- | --- |
| `hub/` | In-car collector, Elixir OTP release |
| `drivers/` | The three Python drivers the hub runs as ports (BLE bridge, Bluetti, Starlink) |
| `server/` | Phoenix LiveView app: dashboards, admin, alert rules, notifications |
| `contracts/` | JSON Schemas for telemetry messages and the trip export |
| `infra/` | Fly.io app configs, OpenTofu (DNS, storage) and Ansible (car devices) |
| `hardware/` | Parts list and wiring |
| `docs/` | Architecture, ADRs, failure runbook |
| `samples/` | A made-up trip export for the demo (the replay's made-up recording is `hub/priv/replay/sample.jsonl`) |

## How it fits together

```
 car                                  cloud                         screens
 ───                                  ─────                         ───────
 OBD, Starlink, Bluetti, IMU ─┐
 cabin camera (RTSP→SRT) ─────┼─► hub ──WebSocket/TLS, SRT───────► server ──► PWA (phone, laptop)
 dashcam USB gadget ──────────┘   (offline queue in SQLite)         │
 iPhone (Overland) ─────────────────────── HTTPS ──────────────────►┘──► Pushover, Telegram, e-mail, SMS
                                     (Fly.io, São Paulo)
```

## Ground rules

- Read-only towards the car, the power station and the camera. No command that changes their state.
- No real trip data in this repository, in any form. Only the schema and a generated sample trip. `data/` is git-ignored, gitleaks runs on every commit, and a local hook blocks words from the real trip (see `scripts/check-trip-words.sh`).
- The whole system must run from recorded data, with no hardware attached.

## Development

Requirements: Elixir 1.20 / Erlang OTP 28, PostgreSQL, Python 3.12 for the hooks. See [`hub/README.md`](hub/README.md) and [`server/README.md`](server/README.md) to run each side; the hub's fake sources feed the server's `/health` page end to end with no hardware.

Every PR shows how it was validated: browser journeys with before × after screenshots and step-by-step flipbooks for UI changes (`server/e2e`), shared contract examples for backend changes (`contracts/examples`). See [CONTRIBUTING.md](CONTRIBUTING.md#validation-every-pr-shows-how-it-was-checked).

Set up the hooks once:

```sh
pipx install pre-commit   # or: uv tool install pre-commit
pre-commit install
```

Optional real-trip word list, kept outside the repo:

```sh
mkdir -p ~/.config/overlander-hub
$EDITOR ~/.config/overlander-hub/trip-words.txt   # one word per line
```

## License

Apache License 2.0. See [LICENSE](LICENSE).
