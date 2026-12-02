# 2. Run the server on Fly.io instead of a self-managed VPS

Date: 2026-12-02

## Status

Accepted. Two points are still to be verified against Fly.io's current docs before the steps that depend on them (see "Open points").

## Context

The technical plan put the server on one VPS in São Paulo (4 GB), with Caddy, PostgreSQL, Mosquitto and MediaMTX under Docker Compose, Tailscale for private access, and OpenTofu + Ansible to rebuild it with one command.

That leaves the operating system, firewall, TLS, deploys, rollbacks and database backups to us, for a project with one maintainer and a hard deadline (the trip). The server side is a Phoenix app, which Fly.io supports natively, and the project already ships `dns_cluster`, which Fly uses to cluster instances.

Managed Postgres alone (e.g. Supabase) was considered and rejected as the main change: Phoenix, MQTT and the video relay still need long-running processes, so it would add a vendor without removing the server.

## Decision

Run the server components as Fly.io apps in the São Paulo region (`gru`):

| Component | On Fly.io | Reachable from |
| --- | --- | --- |
| Phoenix (`server/`) | app built from a release Dockerfile; HTTPS by Fly's proxy; migrations as the release command | public HTTPS for readers and the phone feed |
| PostgreSQL | Fly Managed Postgres if it is offered in `gru`; otherwise decided then (see "Open points") | private network only |
| Mosquitto | its own app with a volume, no public service; per-device users and ACLs | private network only (SG-02) |
| MediaMTX (#17) | decided after a spike (see "Open points") | — |

- The Pi and the MacBook reach the private network over WireGuard (a Fly peer) or Tailscale; the choice is made with the Mosquitto step.
- Configuration lives in the repo as one `fly.toml` per app under `infra/fly/`; secrets are Fly secrets, with the source of truth encrypted in the repo (SOPS + age) as planned.
- Deploys run from GitHub Actions (manual dispatch or tag, with approval), never from a laptop or an agent session. Rollback is redeploying the previous release.
- OpenTofu keeps only what Fly does not manage: DNS and object storage. Ansible keeps the Pi and the MacBook (#19).
- Database backups to object storage stay in scope (#30) regardless of what Fly snapshots offer.

## Open points (verify before the step that needs them)

1. **Postgres in `gru`:** whether Fly Managed Postgres is available in São Paulo, and what it includes (backups, HA). If not, choose between Fly's unmanaged Postgres app and an external managed Postgres in São Paulo.
2. **Video:** the cabin camera relay needs SRT in (can ride the private network) and WebRTC out to readers' browsers (UDP, or a TCP fallback). Fly's UDP support has its own rules. A spike decides between MediaMTX on Fly and a small separate host just for video.

## Consequences

- No OS patching, firewall, Caddy or certificates to maintain; deploys and rollbacks come with the platform.
- More moving parts than one box: several apps, each with its own `fly.toml`, plus a private network to join from the car.
- Vendor coupling is moderate: apps are Docker images and config is plain files, so moving to a VPS later remains possible.
- Plan items IC-01/IC-02 change shape: "rebuild with one command" becomes "deploy the apps from the repo with one workflow" plus restoring the database backup.
