# infra

The server runs on Fly.io ([ADR 0002](../docs/adr/0002-deploy-on-fly.md)); the car's devices are provisioned with Ansible.

| Folder | Tool | Covers |
| --- | --- | --- |
| `fly/` | Fly.io (`fly.toml` per app) | Phoenix server, Mosquitto, later the video relay |
| `tofu/` | OpenTofu | DNS and object storage (what Fly does not manage) |
| `ansible/` | Ansible | One playbook per device role: pi, mac |

Deploys run from GitHub Actions, never from a laptop. Secrets live in the owner's password manager and are copied to Fly secrets, the GitHub `production` environment, or the device by Ansible; nothing secret is committed, encrypted or not ([ADR 0003](../docs/adr/0003-secrets-in-a-password-manager.md)).
