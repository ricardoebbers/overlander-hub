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
| `HUB_MAX_INFLIGHT` | `32` | uplink window: messages awaiting PUBACK at once (`1` = one at a time) |

## Test

```sh
mix test                      # unit, property and integration tests; no broker needed
mix test --include mqtt       # also publish to a real broker on localhost:1883
mix test --only bench         # uplink throughput, max_inflight 1 vs 32, 50 ms PUBACK delay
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
| `Hub.Queue` | Outbox: `push/1` (seq + validate + insert in one transaction), `enqueue/1`, `peek/2`, `ack/1`, `depth/0` |
| `Hub.Uplink` | Drains the outbox in seq order with a window of in-flight messages; acks after PUBACK; exponential backoff while the broker is down (see [Uplink](#uplink)) |
| `Hub.Publisher` | Behaviour (`publish_async/3` + reply message, `publish/3`); `Hub.Publisher.Mqtt` (Tortoise311, QoS 1) and `Hub.Publisher.Memory` (tests; can delay, hold, lose and fail PUBACKs) |
| `Hub.Heartbeat` | Every 30 s: `hub` / `heartbeat` with `active_collector` and `queue_depth` |
| `Hub.Health` | Per source: status, last reading, last error; `Hub.Health.snapshot/0` |
| `Hub.Config` | Turns the `:hub` app env into pipeline options |

## Uplink

`Hub.Uplink` publishes the outbox lowest seq first with `publish_async/3` and keeps up to `max_inflight` messages (default 32) awaiting their PUBACK, instead of waiting a full round trip per message. Over Starlink (40–80 ms to the broker) one at a time tops out at 12–25 msg/s, so a 10-hour backlog (~65k messages) took about an hour; a window of 32 allows 400–800 msg/s at that latency, about two minutes for the same backlog if the link and the SD card keep up. `max_inflight: 1` is the old behaviour.

- **Ack rule: only the contiguous acked prefix leaves the outbox.** A PUBACK for seq 7 while seq 5 is still unacked is remembered, but 7 stays in the outbox (and in the window) until 5 and 6 are acked. So the outbox is always the suffix of the seq range that is not confirmed, a crash or power cut resumes exactly from the lowest unconfirmed seq, and nothing is ever deleted ahead of a message the broker has not confirmed. MQTT acks in order on one connection, so this rarely holds anything back; the cost is at most `max_inflight` extra duplicates per failure.
- **Order:** messages go out in seq order on one connection (MQTT 3.1.1 keeps QoS 1 publish order per connection). After any failure the window is dropped and re-sent from the lowest unacked seq, in order, so a subscriber never sees seq n+1 before it has seen n.
- **Failures:** `publish_async/3` returning an error, an `{:error, _}` reply, or a PUBACK missing for `ack_timeout_ms` (default 10 s). The confirmed prefix is acked, late replies for the dropped window are ignored, and the uplink retries after `backoff_min_ms` doubling up to `backoff_max_ms`. The backoff resets after `max_inflight` acks in a row or when the outbox is empty.
- PUBACKs that arrive together are deleted in one SQLite transaction (one fsync instead of one per message).

Delivery is at-least-once: a message whose PUBACK was lost (or that was in the window when something failed) goes out again with the same seq, and the server drops it by `(device, stream, seq)`. `stream` is a random id created with the local database (`Hub.Store`), so a reinstall starting again at seq 0 is never taken for duplicates. On a reconnect Tortoise311 also re-sends its own unacknowledged publishes once before the uplink's re-send, so an outage can produce up to two copies of the window; both runs are in seq order.

Measured (2026-12, x86 dev box, SQLite on local disk):

| | `max_inflight 1` | `max_inflight 32` |
| --- | --- | --- |
| Memory publisher, 50 ms PUBACK delay (`mix test --only bench`) | 19 msg/s | 608 msg/s |
| Mosquitto on localhost, 5,000 queued envelopes | 1,476 msg/s | 3,354 msg/s |

On localhost the round trip is negligible, so the second row mostly measures SQLite and JSON; the first row is the one that predicts Starlink. With Mosquitto killed and restarted mid-drain (20,000 envelopes, window 32), a subscriber received all 20,000 seqs with no gap and 34 duplicates (the 32-message window plus 2 redelivered by the broker to the subscriber).
