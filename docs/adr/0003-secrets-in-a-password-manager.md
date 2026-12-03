# 3. Keep secrets in the owner's password manager, not in the repository

Date: 2026-12-02

## Status

Accepted. The backup key pair was added by [ADR 0005](0005-database-backup-to-tigris.md); the Pushover application token by #25. Replaces the "source of truth encrypted in the repo (SOPS + age)" part of [ADR 0002](0002-deploy-on-fly.md); the rest of 0002 stands. The MQTT and Mosquitto entries were replaced by the hub's ingest token when [ADR 0004](0004-hub-uplink-over-websocket.md) dropped MQTT. Since #19 the hub's ingest token is created by Pi provisioning and kept only on the Pi, not in the password manager (see Decision).

## Context

ADR 0002 kept the plan's idea of committing every secret to this repository, encrypted with SOPS and an age key held by the owner, so the whole system could be rebuilt with one command. Nothing of it was built.

The repository is public. Ciphertext committed here stays in its history for good, so if the age key ever leaked, every secret the project ever had would leak with it. The approach also brings tools (sops, age), a decryption step in deploys and provisioning, and the risk of committing a file before it is encrypted.

What the project actually holds is small and almost all of it can be regenerated in minutes:

| Secret | Used by | If lost |
| --- | --- | --- |
| `SECRET_KEY_BASE` | Phoenix | generate a new one; everyone signs in again |
| `DATABASE_URL` | Phoenix | given again by Fly Managed Postgres |
| Ingest token per hub device | hub (`HUB_INGEST_TOKEN`); the server keeps only its hash | `make pi` creates a new one and revokes the old ([ADR 0004](0004-hub-uplink-over-websocket.md), `infra/README.md`) |
| Tailscale auth key | Pi, MacBook, if remote access still needs it (telemetry no longer does, ADR 0004) | create a new one in the Tailscale admin |
| Tigris access key (`fly storage create`, [ADR 0005](0005-database-backup-to-tigris.md)); DNS credentials (OpenTofu) | backups, DNS | create new ones at the provider |
| Backup private key ([ADR 0005](0005-database-backup-to-tigris.md)) | the owner, to decrypt a backup; never on Fly or Tigris | **cannot be regenerated**: every backup made for it becomes unreadable |
| Pushover application token (`PUSHOVER_APP_TOKEN`, #25) | Phoenix, to send notifications | regenerate it on the application's page at pushover.net |

Passkeys and ingest tokens are not in this list: the server stores only public keys and SHA-256 hashes, and the raw ingest token lives in the phone's app.

## Decision

- **Source of truth: the owner's password manager.** One entry per secret above, with where it is used. Its vault must be available offline on the MacBook and the phone, since a device may need rebuilding on the road.
- **Fly secrets** hold what the apps read at runtime (`fly secrets set`). `fly secrets list` shows only digests, but anyone with deploy or SSH access to an app can read its secrets inside the machine, so Fly access is granted as carefully as the password manager.
- **GitHub Actions** holds one Fly deploy token, scoped to the `overlander-hub` app, as the secret `FLY_API_TOKEN` of the `production` environment, which only `main` can use (#69). It is not kept in the password manager: a lost or leaked one is revoked and replaced (`infra/README.md`). Other credentials a later workflow needs (storage, DNS) go in that environment too.
- **The car's devices** get their secrets from Ansible, run from the MacBook: it asks for them at provisioning time (or reads them from environment variables the owner fills from the password manager) and writes only that device's secrets to a root-owned `0600` file its service loads. On the Pi and the MacBook a Tailscale auth key is used once and not kept on disk. The hub's ingest token is the exception: provisioning creates a new one on the server (which revokes the device's old ones) and writes it straight to the Pi, so it is never copied by hand or kept anywhere else; a lost one is replaced, not restored.
- **Nothing secret is committed**, encrypted or not. `.env*`, key files and Ansible files named `*secret*` are git-ignored, and gitleaks has no exception for encrypted files.

## Consequences

- No sops, age or decryption step anywhere; a leaked repository or history exposes nothing.
- Rebuilding is no longer one command: the deploy workflow and the Ansible playbooks document which values to copy from the password manager. Everything above but the backup private key can be regenerated: losing the password manager costs rotations and the ability to read existing backups, not the live data.
- Rotation is per secret and documented next to the place that reads it.
- Open: OpenTofu state can contain credentials; where it is stored is decided when `infra/tofu/` gets its first resource.
