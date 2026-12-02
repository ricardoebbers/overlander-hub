# hub

In-car collector. Elixir OTP release built for arm64 (Raspberry Pi 4/3B), with macOS as the standby collector.

- One supervised process per source; the supervision tree also feeds the health dashboard.
- Every source implements the `Source` behaviour and ships a fake for tests and demos.
- Offline queue in SQLite, drained in order to MQTT (QoS 1) when the link comes back.
- Python drivers from `../drivers` start and stop under MuonTrap ports (not wired yet).

Messages follow [`../contracts`](../contracts/README.md): one `message.schema.json` envelope per MQTT message on `overlander/v1/<device>/<source>`, QoS 1, client id `hub-<device>`.

## Run

Needs Elixir 1.20 / OTP 28 and an MQTT broker (Mosquitto on `localhost:1883` by default).

```sh
cd hub
mix deps.get
iex -S mix                    # dev: the four fake sources, publishing to localhost:1883
HUB_REPLAY=sample iex -S mix  # play priv/replay/sample.jsonl in a loop instead
HUB_REPLAY=path/to/trip.jsonl iex -S mix
```

Watch it arrive: `mosquitto_sub -h localhost -t 'overlander/#' -v`. In iex, `Hub.health()` shows every source, the uplink and the MQTT connection; `Hub.queue_depth()` shows what is waiting to go out.

If the build machine cannot reach GitHub, build the SQLite NIF from source: `EXQLITE_FORCE_BUILD=true mix deps.compile exqlite` (needs gcc and make).

### Configuration

`config/config.exs` lists every key with its default; `dev.exs` adds the fakes, `test.exs` switches to the in-memory publisher and starts nothing. Environment overrides (`config/runtime.exs`, dev and prod):

| Variable | Default | |
| --- | --- | --- |
| `HUB_DEVICE_ID` | `dev-hub` | envelope `device`, topic, client id |
| `HUB_DATA_DIR` | `data` (relative to the working directory, git-ignored) | SQLite file `hub.db` |
| `HUB_MQTT_HOST` / `HUB_MQTT_PORT` | `localhost` / `1883` | |
| `HUB_MQTT_USER` / `HUB_MQTT_PASSWORD` | unset | from the environment only, never committed |
| `HUB_REPLAY` | unset | `sample` or a JSONL path; replaces the configured sources |

## Test

```sh
mix test                      # unit, property and integration tests; no broker needed
mix test --include mqtt       # also publish to a real broker on localhost:1883
mix format --check-formatted
mix compile --warnings-as-errors
mix credo --strict
mix dialyzer                  # first run builds PLTs in priv/plts (about 2 minutes)
```

## Module map

| Module | Role |
| --- | --- |
| `Hub.Pipeline` | Supervision tree (`rest_for_one`): Health, Store, sources, Heartbeat, publisher, Uplink |
| `Hub.Message` | Builds envelopes; validates them against `contracts/message.schema.json` (compiled in at build time) |
| `Hub.Source` | Behaviour: `source_id/0`, `default_interval_ms/0`, `init/1`, `poll/1` |
| `Hub.Source.Runner` | One GenServer per source: polls, stamps, enqueues; reports to Health |
| `Hub.Source.Supervisor` | `one_for_one` over the runners |
| `Hub.Sources.Fake.*` | Deterministic fakes: `Starlink`, `Bluetti`, `Obd`, `Imu` (`:seed`, `:fail_every`) |
| `Hub.Replay` | Source that plays a JSONL recording (`offset_ms`, `source`, `type`, `data`) |
| `Hub.Obd.Elm327` | Pure decoder for ELM327 mode 01 replies (PIDs 0D, 0C, 2F, 42, 5B) |
| `Hub.Store` | Owns the SQLite connection (WAL, `synchronous=FULL`) and runs transactions |
| `Hub.Seq` | Per-device monotonic seq, persisted |
| `Hub.Queue` | Outbox: `push/1` (seq + validate + insert in one transaction), `enqueue/1`, `peek/1`, `ack/1`, `depth/0` |
| `Hub.Uplink` | Drains the outbox in seq order; acks after PUBACK; exponential backoff while the broker is down |
| `Hub.Publisher` | Behaviour; `Hub.Publisher.Mqtt` (Tortoise311, QoS 1) and `Hub.Publisher.Memory` (tests) |
| `Hub.Heartbeat` | Every 30 s: `hub` / `heartbeat` with `active_collector` and `queue_depth` |
| `Hub.Health` | Per source: status, last reading, last error; `Hub.Health.snapshot/0` |
| `Hub.Config` | Turns the `:hub` app env into pipeline options |

Delivery is at-least-once: a message whose PUBACK was lost goes out again with the same seq, and the server drops it by `(device, stream, seq)`. `stream` is a random id created with the local database (`Hub.Store`), so a reinstall starting again at seq 0 is never taken for duplicates.
