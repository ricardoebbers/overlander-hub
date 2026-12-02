# 3. Keep secrets in the owner's password manager, not in the repository

Date: 2026-12-02

## Status

Accepted. Replaces the "source of truth encrypted in the repo (SOPS + age)" part of [ADR 0002](0002-deploy-on-fly.md); the rest of 0002 stands.

## Context

ADR 0002 kept the plan's idea of committing every secret to this repository, encrypted with SOPS and an age key held by the owner, so the whole system could be rebuilt with one command. Nothing of it was built.

The repository is public. Ciphertext committed here stays in its history for good, so if the age key ever leaked, every secret the project ever had would leak with it. The approach also brings tools (sops, age), a decryption step in deploys and provisioning, and the risk of committing a file before it is encrypted.

What the project actually holds is small and almost all of it can be regenerated in minutes:

| Secret | Used by | If lost |
| --- | --- | --- |
| `SECRET_KEY_BASE` | Phoenix | generate a new one; everyone signs in again |
| `DATABASE_URL` | Phoenix | given again by Fly Managed Postgres |
| MQTT password per device and for the server | Mosquitto, hub, server | set a new one on both ends |
| Tailscale auth key | Mosquitto app, Pi, MacBook | create a new one in the Tailscale admin |
| Fly deploy token | GitHub Actions | create a new one |
| Object storage and DNS credentials (#30, OpenTofu) | backups, DNS | create new ones at the provider |

Passkeys and ingest tokens are not in this list: the server stores only public keys and SHA-256 hashes, and the raw ingest token lives in the phone's app.

## Decision

- **Source of truth: the owner's password manager.** One entry per secret above, with where it is used. Its vault must be available offline on the MacBook and the phone, since a device may need rebuilding on the road.
- **Fly secrets** hold what the apps read at runtime (`fly secrets set`). `fly secrets list` shows only digests, but anyone with deploy or SSH access to an app can read its secrets inside the machine, so Fly access is granted as carefully as the password manager.
- **GitHub Actions** holds only the deploy token (and later the storage and DNS credentials), as secrets of a `production` environment that requires the owner's approval.
- **The car's devices** get their secrets from Ansible, run from the MacBook: it asks for them at provisioning time (or reads them from environment variables the owner fills from the password manager) and writes only that device's secrets to a root-owned `0600` file its service loads. On the Pi and the MacBook a Tailscale auth key is used once and not kept on disk.
- **The Mosquitto app on Fly** keeps Tailscale's node state on its volume, so a machine restart reconnects without a key; its auth key is a tagged one held as a Fly secret only for the first start or a lost volume.
- **Nothing secret is committed**, encrypted or not. `.env*`, key files and Ansible files named `*secret*` are git-ignored, and gitleaks has no exception for encrypted files.

## Consequences

- No sops, age or decryption step anywhere; a leaked repository or history exposes nothing.
- Rebuilding is no longer one command: the deploy workflow and the Ansible playbooks document which values to copy from the password manager. Since everything above can be regenerated, losing the password manager costs rotations, not data.
- Rotation is per secret and documented next to the place that reads it.
- Open: OpenTofu state can contain credentials; where it is stored is decided when `infra/tofu/` gets its first resource.
