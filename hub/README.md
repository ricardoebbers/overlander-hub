# hub

In-car collector. Elixir OTP release built for arm64 (Raspberry Pi 4/3B), with macOS as the standby collector.

- One supervised process per source; the supervision tree also feeds the health dashboard.
- Every source implements the `Source` behaviour and ships a fake for tests and demos.
- Offline queue in SQLite, drained in order to the server over a WebSocket when the link comes back.
- Python drivers from `../drivers` start and stop under MuonTrap ports (not wired yet).

Messages follow [`../contracts`](../contracts/README.md): one `message.schema.json` envelope per `reading` push on the server's `readings` channel, deleted from the outbox only after the server's reply ([ADR 0004](../docs/adr/0004-hub-uplink-over-websocket.md)). The other way, the owner can ask from the server's health board to restart one of the hub's own processes (a source's runner, or the uplink): a `restart` push on the same channel, answered with a `restart_reply` push ([ADR 0023](../docs/adr/0023-restart-a-hub-process-from-the-health-board.md)). Nothing is ever sent to the device behind a source.

## Run

Needs Elixir 1.20 / OTP 28 and the server running (`cd server && mix phx.server`, on `localhost:4000` by default) with an ingest token for the hub's device:

```sh
cd server && mix overlander.ingest_token.create "Dev hub" dev-hub   # prints the token once
```

```sh
cd hub
mix deps.get
export HUB_INGEST_TOKEN=...   # the token above; never committed
iex -S mix                    # dev: the four fake sources, sending to ws://localhost:4000
HUB_REPLAY=sample iex -S mix  # play priv/replay/sample.jsonl in a loop instead
HUB_REPLAY=path/to/trip.jsonl iex -S mix
```

Watch it arrive on the server's `/health` page. `scripts/replay-e2e.sh` (from the repository root) does all of this on its own database and port 4200, plays the sample, and passes once the health board shows every source fresh; CI runs it on every PR that touches the hub, the server or the contracts. In iex, `Hub.health()` shows every source, the uplink and the connection to the server (`"server"`); `Hub.queue_depth()` shows what is waiting to go out.

If the build machine cannot reach GitHub, build the SQLite NIF from source: `EXQLITE_FORCE_BUILD=true mix deps.compile exqlite` (needs gcc and make).

### Configuration

`config/config.exs` lists every key with its default; `dev.exs` adds the fakes, `test.exs` switches to the in-memory publisher and starts nothing. Environment overrides (`config/runtime.exs`, dev and prod):

| Variable | Default | |
| --- | --- | --- |
| `HUB_DEVICE_ID` | `dev-hub` | envelope `device`; must be the ingest token's device |
| `HUB_DATA_DIR` | `data` (relative to the working directory, git-ignored) | SQLite file `hub.db` |
| `HUB_SERVER_URL` | `ws://localhost:4000/hub/websocket` | `wss://<host>/hub/websocket` in production; the certificate is checked against the system's CA store |
| `HUB_INGEST_TOKEN` | unset (required) | the device's ingest token; from the environment only, never committed (on the Pi, `/etc/hub/token.env`, written by `make pi`) |
| `HUB_REPLAY` | unset | `sample` or a JSONL path; replaces the configured sources |
| `HUB_MAX_INFLIGHT` | `32` | uplink window: messages awaiting the server's ack at once (`1` = one at a time) |

## Release (the Pi)

```sh
docker build -f hub/Dockerfile --output type=local,dest=out .   # from the repository root; out/hub.tar.gz
```

`mix release` (prod) also packs the release as a tarball; `hub/Dockerfile` builds it in Debian with the server's Elixir and OTP, so it runs on Raspberry Pi OS with its bundled ERTS. CI builds it for arm64 and publishes it on `hub-v*` tags; `make pi` installs it ([`infra/README.md`](../infra/README.md#the-pi)). The release starts with `RELEASE_DISTRIBUTION=none` (`rel/env.sh.eex`): the cookie is the same in every published build, so no Erlang node listens on the car's network, and `bin/hub remote` is not available.

## Test

```sh
mix test                      # unit, property and integration tests; no server needed
mix test --only bench         # uplink throughput, max_inflight 1 vs 32, 50 ms ack delay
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
| `Hub.Uplink` | Drains the outbox in seq order with a window of in-flight messages; deletes after the server's ack; exponential backoff while the server is unreachable (see [Uplink](#uplink)) |
| `Hub.Publisher` | Behaviour (`publish_async/2` + reply message); `Hub.Publisher.Channel` (Slipstream, the server's `readings` channel; also hands the server's `restart` pushes to `Hub.Restart` and pushes the reply) and `Hub.Publisher.Memory` (tests; can delay, hold, lose and fail acks) |
| `Hub.Restart` | The server's `restart` request (`contracts/restart.schema.json`, [ADR 0023](../docs/adr/0023-restart-a-hub-process-from-the-health-board.md)): validates it, has the supervisor of the named source runner (or of `uplink`) stop it and start it again (not counted as a crash), answers `ok`, `unknown_source` or `refused`; never calls a source or a driver |
| `Hub.Heartbeat` | Every 30 s: `hub` / `heartbeat` with `active_collector` and `queue_depth` |
| `Hub.Health` | Per source: status, last reading, last error; `Hub.Health.snapshot/0` |
| `Hub.Config` | Turns the `:hub` app env into pipeline options |

## Uplink

`Hub.Uplink` publishes the outbox lowest seq first with `publish_async/2` and keeps up to `max_inflight` messages (default 32) awaiting the server's ack, instead of waiting a full round trip per message. Over Starlink (40–80 ms to the server) one at a time tops out at 12–25 msg/s, so a 10-hour backlog (~65k messages) took about an hour; a window of 32 allows 400–800 msg/s at that latency, about two minutes for the same backlog if the link and the SD card keep up. `max_inflight: 1` is the old behaviour.

- **Ack rule: only the contiguous acked prefix leaves the outbox.** An ack for seq 7 while seq 5 is still unacked is remembered, but 7 stays in the outbox (and in the window) until 5 and 6 are acked. So the outbox is always the suffix of the seq range that is not confirmed, a crash or power cut resumes exactly from the lowest unconfirmed seq, and nothing is ever deleted ahead of a message the server has not confirmed. The server acks in order on one WebSocket, so this rarely holds anything back; the cost is at most `max_inflight` extra duplicates per failure.
- **Order:** messages go out in seq order on one WebSocket, and the server's channel handles them one at a time in that order. After any failure the window is dropped and re-sent from the lowest unacked seq, in order, so the server never sees seq n+1 before it has seen n.
- **Failures:** `publish_async/2` returning an error (e.g. not joined yet), an `{:error, _}` reply (the connection or the channel dropped, or an unexpected reply), or an ack missing for `ack_timeout_ms` (default 10 s). The confirmed prefix is acked, late replies for the dropped window are ignored, and the uplink retries after `backoff_min_ms` doubling up to `backoff_max_ms`. The backoff resets after `max_inflight` acks in a row or when the outbox is empty.
- Acks that arrive together are deleted in one SQLite transaction (one fsync instead of one per message).
- A reading the server rejects for good (a `rejected` reply) counts as acked and is logged: sending it again would never succeed and would block everything behind it.

Delivery is at-least-once: a message whose ack was lost (or that was in the window when something failed) goes out again with the same seq, and the server drops it by `(device, stream, seq)`. `stream` is a random id created with the local database (`Hub.Store`), so a reinstall starting again at seq 0 is never taken for duplicates.

Measured (2026-12, x86 dev box, SQLite on local disk):

| | `max_inflight 1` | `max_inflight 32` |
| --- | --- | --- |
| Memory publisher, 50 ms ack delay (`mix test --only bench`) | 19 msg/s | 608 msg/s |
| `mix phx.server` on localhost, 5,000 queued envelopes, each stored in PostgreSQL before its ack | 446 msg/s | 759 msg/s |

On localhost the round trip is negligible, so the second row mostly measures the server storing one reading at a time; the first row is the one that predicts Starlink. With the server stopped for 20 s while the fake sources kept producing, and started again, PostgreSQL held seq 0 to 158 with no gap.
