# 2. Run the server on Fly.io instead of a self-managed VPS

Date: 2026-12-02

## Status

Accepted; deploys on every green push to `main` since #69 (see Decision). The secrets part is superseded by [ADR 0003](0003-secrets-in-a-password-manager.md), and the Mosquitto app and Tailscale for telemetry by [ADR 0004](0004-hub-uplink-over-websocket.md) (the hub sends readings to the Phoenix app over a WebSocket). Object storage for backups is Tigris through Fly, [ADR 0005](0005-database-backup-to-tigris.md). Facts about Fly.io were checked against its docs on 2026-12-02 (see below); only video on Fly is still open (#47).

## Context

The technical plan put the server on one VPS in São Paulo (4 GB), with Caddy, PostgreSQL, Mosquitto and MediaMTX under Docker Compose, Tailscale for private access, and OpenTofu + Ansible to rebuild it with one command.

That leaves the operating system, firewall, TLS, deploys, rollbacks and database backups to us, for a project with one maintainer and a hard deadline (the trip). The server side is a Phoenix app, which Fly.io supports natively, and the project already ships `dns_cluster`, which Fly uses to cluster instances.

Managed Postgres alone (e.g. Supabase) was considered and rejected as the main change: Phoenix, MQTT and the video relay still need long-running processes, so it would add a vendor without removing the server.

## Decision

Run the server components as Fly.io apps in the São Paulo region (`gru`):

| Component | On Fly.io | Reachable from |
| --- | --- | --- |
| Phoenix (`server/`) | app built from a release Dockerfile; HTTPS by Fly's proxy; migrations as the release command | public HTTPS for readers and the phone feed |
| PostgreSQL | Fly Managed Postgres in `gru`, Developer plan to start | private network only |
| Mosquitto | its own app with a volume, no public service; per-device users and ACLs | private network only (SG-02) |
| MediaMTX (#17) | decided after a spike (#47) | — |

- The Pi and the MacBook reach the private network through Tailscale running in the Mosquitto app (`gru` has no Fly WireGuard gateway).
- Configuration lives in the repo as one `fly.toml` per app under `infra/fly/`; secrets are Fly secrets, with the source of truth in the owner's password manager ([ADR 0003](0003-secrets-in-a-password-manager.md), which replaced the planned SOPS + age files).
- Every push to `main` that touches the server and whose CI jobs pass is deployed by the `deploy` job in `.github/workflows/ci.yml`, with a deploy token scoped to the app that only `main` can use (#69). This replaces "deploys only when the owner presses Deploy" (#50), changed by the owner on 2026-12-02 once the app was live. The Fly dashboard's "Deploy on push" stays off: Fly does not document whether it waits for CI. Its Deploy button is still a manual way in. Rollback is redeploying the previous release.
- OpenTofu keeps only what Fly does not manage: DNS and object storage (since ADR 0005 object storage is Tigris, created by `fly storage create`, so only DNS). Ansible keeps the Pi and the MacBook (#19).
- Database backups to object storage stay in scope (#30) regardless of what Fly snapshots offer (done by ADR 0005).

## Verified against Fly.io's docs (2026-12-02)

| Question | Answer | Source |
| --- | --- | --- |
| Managed Postgres in São Paulo? | Yes: `gru` is an MPG region. | [Regions](https://docs.fly.io/reference/regions.md) |
| What MPG includes | Managed backups, HA with automatic failover, encryption, metrics; Postgres 16–18. | [Managed Postgres](https://docs.fly.io/postgres/index.md) |
| Cheapest plan | **Developer, US$ 4 / 30 days**: two-node HA (256 MB each), up to 20 direct connections (no PgBouncer), up to 5 GB, one daily backup kept 1 day, no point-in-time restore, maintenance at any time, pauses after 15 min with no connections. **Basic, US$ 38/month**: 1 GB, PgBouncer, backups kept 10 days, point-in-time restore, weekly maintenance window. | [Developer plan](https://docs.fly.io/postgres/developer-plan.md), [pricing table](https://docs.fly.io/postgres/index.md) |
| Phoenix with MPG | Through PgBouncer (Basic and up): `prepare: :unnamed`, migrations over the direct URL. Developer connects directly. | [Phoenix guide](https://docs.fly.io/postgres/guides-examples/phoenix-guide.md) |
| Private network from outside | Apps share an IPv6 WireGuard mesh (6PN, `.internal` names). Outside devices join with a WireGuard peer through a gateway region — **`gru` has no gateway**, so a peer would route through another region. | [Private networking](https://docs.fly.io/networking/private-networking.md), [Regions](https://docs.fly.io/reference/regions.md) |
| UDP | Needs a dedicated IPv4 (US$ 2/month), binding to `fly-global-services` on the same external port, no fixed MTU, no QUIC. UDP works over the private network. | [UDP and TCP](https://docs.fly.io/networking/udp-and-tcp.md), [Pricing](https://docs.fly.io/about/pricing.md) |
| Volumes | Tied to one region; daily snapshots kept 5 days by default (1–60 configurable). | [Volume snapshots](https://docs.fly.io/volumes/snapshots.md) |
| Infrastructure as code | "Fly.io has no Terraform provider": flyctl + GitHub Actions or the Machines API. | [Without Terraform](https://docs.fly.io/blueprints/infra-automation-without-terraform.md) |
| Machine prices | `shared-cpu-1x`: 256 MB US$ 2.19, 512 MB US$ 3.69, 1 GB US$ 6.70 per month (US example; prices vary by region). Outbound data from South America US$ 0.04/GB. | [Pricing](https://docs.fly.io/about/pricing.md) |

### What this changes

- **Postgres:** start on the **Developer plan** in `gru`. It keeps a backup for one day only, so our own daily `pg_dump` to object storage (#30) is required, not optional. Watch the **5 GB limit**: raw telemetry for the whole trip may not fit, so readings need a retention/downsampling policy, or the cluster moves to Basic before the trip. The app must reconnect cleanly (maintenance can happen at any time).
- **Car ↔ server:** with no WireGuard gateway in `gru`, the Pi and the MacBook join through **Tailscale running inside the Mosquitto app** (as the plan already assumed), not through a Fly WireGuard peer. The owner's devices use the same Tailscale network for owner-only pages.
- **Video:** still open. UDP is possible but needs a dedicated IPv4 and `fly-global-services` binding; WebRTC from MediaMTX under those rules must be proven by the spike (#47) before #17 commits to Fly.
- **Rough monthly cost before the trip** (US prices as a lower bound; `gru` may cost more): Phoenix 1 GB ≈ 6.70 + Mosquitto 256 MB ≈ 2.19 + MPG Developer 4.00 + a little egress ≈ **US$ 13–15**, plus US$ 2 for a dedicated IPv4 only if video runs on Fly.

## Consequences

- No OS patching, firewall, Caddy or certificates to maintain; deploys and rollbacks come with the platform.
- More moving parts than one box: several apps, each with its own `fly.toml`, plus a private network to join from the car.
- Vendor coupling is moderate: apps are Docker images and config is plain files, so moving to a VPS later remains possible.
- Plan items IC-01/IC-02 change shape: "rebuild with one command" becomes "deploy the apps from the repo with one workflow" plus restoring the database backup.
