# overlander-hub — instructions for coding agents

Telemetry, alerts and a daily checklist for a long road trip by car. `hub/` runs in the car (Elixir OTP), `server/` is a Phoenix LiveView app, `contracts/` holds the JSON Schemas both sides validate against. Read `README.md`, `contracts/README.md` and the README of the app you touch before changing it.

## No real trip data — the one rule that is never bent

The repository is public. Never write the real route, places, dates, lodgings, bookings, contacts, people's names, the plate, recordings or photos anywhere: code, tests, fixtures, docs, commit messages, issues, PR text. Use made-up data (coordinates in open ocean, generic names such as "Pessoa Teste"). Hooks in `.claude/settings.json` block writes under any `data/` directory and run `scripts/check-trip-words.sh` after every edit; treat their refusals as hard stops, never work around them.

## Commands

Prefix every shell command with `export LANG=C.UTF-8 LC_ALL=C.UTF-8` (Elixir warns and misbehaves without UTF-8).

| Where | Check (all must pass before a PR) |
| --- | --- |
| `hub/` | `mix format --check-formatted && mix compile --warnings-as-errors && mix credo --strict && mix test` (`mix test --include mqtt` needs Mosquitto on `localhost:1883`) |
| `server/` | same four, with PostgreSQL on localhost (`postgres`/`postgres`) |
| root | `check-jsonschema --check-metaschema contracts/*.schema.json`, `shellcheck scripts/*.sh .claude/hooks/*.sh` |

End to end without hardware: Mosquitto + `cd server && mix phx.server` + `cd hub && mix run --no-halt` (fake sources) → `/saude` shows fresh tiles. Passkey UI: `node server/e2e/passkey_e2e.js "<invite url>" <out dir>` against a dev server.

## Definition of done

1. The change answers one issue; the PR says `Closes #N`.
2. Tests for the acceptance criteria exist and were seen failing before the fix when it is a bug.
3. All checks in the table pass; no new warnings.
4. Anything a person sees in the browser was exercised in a real browser, not only in LiveView tests.
5. `/code-review` (or an independent reviewer) ran on the diff and its findings were fixed or answered.
6. The app README (module map, run instructions) and `CHANGELOG.md` reflect the change.

Report what was run and what was not. Never claim a check that did not run.

## Contracts

- `contracts/message.schema.json` is shared by hub and server. A change there needs tests on both sides in the same PR.
- Readings are identified by `(device, stream, seq)`. `stream` changes on reinstall; never key on `(device, seq)` alone.
- MQTT: topic `overlander/v1/<device>/<source>`, QoS 1, the hub deletes from its outbox only after PUBACK.

## Conventions

- Branch per issue (`feat/…`, `fix/…`, `docs/…`), Conventional Commits, PR into `main`. Do not push to `main`.
- Code, comments, commit messages and repo docs in English. UI text in Brazilian Portuguese.
- Requirement ids in issues and comments (`AD-01`, `TR-03`) refer to the private technical plan; the issue text has what you need.
- Sources are read-only: no command that changes the car, the power station or the cameras (FD-01).
- One supervised process per source in the hub; every source has a fake for tests (CD-05).
- Prefer the existing library choices (Tortoise311, JSV, Exqlite, Wax, Oban when it lands). Ask before adding a dependency.
- A decision that changes architecture or a contract gets an ADR in `docs/adr/`.

## Environment notes

- Elixir 1.20 / OTP 28. Hooks need `jq` and `bash`.
- Server-only Phoenix guidance for agents lives in `server/AGENTS.md` (imported by `server/CLAUDE.md`).
