# infra

The server runs on Fly.io ([ADR 0002](../docs/adr/0002-deploy-on-fly.md)); the car's devices are provisioned with Ansible.

| Folder | Tool | Covers |
| --- | --- | --- |
| `fly/` | Fly.io (`fly.toml` per app) | Phoenix server, Mosquitto, later the video relay |
| `tofu/` | OpenTofu | DNS and object storage (what Fly does not manage) |
| `ansible/` | Ansible | One playbook per device role: pi, mac |

Deploys run from GitHub Actions, never from a laptop. Secrets are Fly secrets whose source of truth is encrypted in the repo with SOPS + age. The age key lives in a password manager and on paper, never here.
