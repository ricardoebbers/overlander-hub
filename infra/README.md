# infra

| Folder | Tool | Covers |
| --- | --- | --- |
| `tofu/` | OpenTofu | VPS, DNS, object storage |
| `ansible/` | Ansible | One playbook per role: pi, mac, server |
| `compose/` | Docker Compose | Server services with pinned versions |

Secrets are encrypted with SOPS + age. The age key lives in a password manager and on paper, never here.
