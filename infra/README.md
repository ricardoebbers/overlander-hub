# infra

The server runs on Fly.io ([ADR 0002](../docs/adr/0002-deploy-on-fly.md)); the car's devices are provisioned with Ansible.

| Folder | Tool | Covers |
| --- | --- | --- |
| `fly/` | Fly.io (one toml per app) | Phoenix server (`server.toml`), later Mosquitto and the video relay |
| `tofu/` | OpenTofu | DNS and object storage (what Fly does not manage) |
| `ansible/` | Ansible | One playbook per device role: pi, mac |

Secrets live in the owner's password manager and are copied to Fly secrets or to the device by Ansible; nothing secret is committed, encrypted or not ([ADR 0003](../docs/adr/0003-secrets-in-a-password-manager.md)).

## Server on Fly.io

App `overlander-hub` in `gru`, public at `https://overlander-hub.fly.dev`, with a Fly Managed Postgres cluster (Developer plan) in the same organization.

**App settings in the Fly dashboard** (Settings → GitHub repository): working directory empty (the build needs `contracts/` from the repository root), config path `infra/fly/server.toml`, **Deploy on push off**.

**Deploy:** press Deploy in the app's dashboard. Fly builds `server/Dockerfile`, runs `/app/bin/migrate` as the release command, and switches traffic once `GET /sign-in` answers 200. Keep one machine: the autostart ticker must not run twice, and after #49 two MQTT clients sharing the id `server` would disconnect each other. Fly may create two machines on the first deploy, so check the Machines page afterwards and run `fly scale count 1 -a overlander-hub` if needed.

**Rollback:** redeploy the previous release's image, which `fly releases --image -a overlander-hub` lists: `fly deploy --image <that image> --config infra/fly/server.toml`. Migrations are not rolled back; a release that needs a down migration is fixed forward.

### Secrets

Non-secret settings (`PHX_HOST`, `PORT`, `ECTO_IPV6`, `POOL_SIZE`, `MQTT_INGEST`) are in `server.toml`. Secrets are set in the app's Secrets page (or `fly secrets set`) and kept in the password manager:

| Secret | How to create or restore it | Rotating it |
| --- | --- | --- |
| `DATABASE_URL` | Attach the Postgres cluster to the app (Postgres → Connect, or `fly mpg attach`); on the Developer plan it is the direct URL | Reset the user's password in the cluster, attach again |
| `SECRET_KEY_BASE` | `mix phx.gen.secret` (or `openssl rand -base64 48`) | Set a new one; everyone signs in again |

Restoring the app from nothing: create it, link the repository with the settings above, attach the cluster, set `SECRET_KEY_BASE` from the password manager, press Deploy.
