# overlander-hub

Live telemetry, alerts and a daily checklist for a long road trip by car.

A small computer in the car reads the vehicle (OBD), the cabin camera, the Starlink dish, the portable power station and a motion sensor. It forwards everything to a server, which works out whether things look normal, warns the people who signed up, and serves a dashboard for both the driver and anyone following along.

> Status: early scaffolding. Nothing here runs yet.

## Layout

| Folder | Contents |
| --- | --- |
| `hub/` | In-car collector, Elixir OTP release |
| `drivers/` | The three Python drivers the hub runs as ports (BLE bridge, Bluetti, Starlink) |
| `server/` | Phoenix LiveView app: dashboards, admin, alert rules, notifications |
| `contracts/` | JSON Schemas for telemetry messages and the trip export |
| `infra/` | OpenTofu, Ansible and Docker Compose |
| `hardware/` | Parts list and wiring |
| `docs/` | Architecture, ADRs, failure runbook |
| `samples/` | A made-up trip used by the replay and the demo |

## How it fits together

```
 car                                  cloud                         screens
 ───                                  ─────                         ───────
 OBD, Starlink, Bluetti, IMU ─┐
 cabin camera (RTSP→SRT) ─────┼─► hub ──MQTT/SRT over Tailscale──► server ──► PWA (phone, laptop)
 dashcam USB gadget ──────────┘   (offline queue in SQLite)         │
 iPhone (Overland) ─────────────────────── HTTPS ──────────────────►┘──► Pushover, Telegram, e-mail, SMS
```

## Ground rules

- Read-only towards the car, the power station and the camera. No command that changes their state.
- No real trip data in this repository, in any form. Only the schema and a generated sample trip. `data/` is git-ignored, gitleaks runs on every commit, and a local hook blocks words from the real trip (see `scripts/check-trip-words.sh`).
- The whole system must run from recorded data, with no hardware attached.

## Development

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
