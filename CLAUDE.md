# overlander-hub — instructions for coding agents

Telemetry, alerts and a daily checklist for a long road trip by car. `hub/` runs in the car (Elixir OTP), `server/` is a Phoenix LiveView app, `contracts/` holds the JSON Schemas both sides validate against. Read `README.md`, `contracts/README.md` and the README of the app you touch before changing it.

## No real trip data — the one rule that is never bent

The repository is public. Never write the real route, places, dates, lodgings, bookings, contacts, people's names, the plate, recordings or photos anywhere: code, tests, fixtures, docs, commit messages, issues, PR text. Use made-up data (coordinates in open ocean, generic names such as "Pessoa Teste"). Hooks in `.claude/settings.json` block writes under any `data/` directory and run `scripts/check-trip-words.sh` after every edit; treat their refusals as hard stops, never work around them.

## Commands

Prefix every shell command with `export LANG=C.UTF-8 LC_ALL=C.UTF-8` (Elixir warns and misbehaves without UTF-8).

| Where | Check (all must pass before a PR) |
| --- | --- |
| `hub/` | `mix format --check-formatted && mix compile --warnings-as-errors && mix credo --strict && mix test` |
| `server/` | same four, plus `mix gettext.extract --check-up-to-date`, with PostgreSQL on localhost (`postgres`/`postgres`) |
| root | `check-jsonschema --check-metaschema contracts/*.schema.json`, `check-jsonschema --schemafile contracts/message.schema.json contracts/examples/message/valid/*.json`, `shellcheck scripts/*.sh .claude/hooks/*.sh .github/scripts/*.sh server/e2e/*.sh server/rel/overlays/bin/*`, `.github/scripts/*.test.sh`, `scripts/backup-restore-test.test.sh` (needs Docker), `ansible-playbook -i 'pi4-a.local,' --syntax-check infra/ansible/pi.yml` |

End to end without hardware: `cd server && mix phx.server` + an ingest token for the hub's device (`mix overlander.ingest_token.create NAME dev-hub`) + `cd hub && HUB_INGEST_TOKEN=... mix run --no-halt` (fake sources) → `/health` shows fresh tiles.

Browser journeys: `server/e2e/run.sh` (own database `overlander_e2e`, port 4100, no hub; needs `npm ci` in `server/e2e` once). Screenshots land in `server/e2e/artifacts/shots/`, videos in `test-results/`; `node server/e2e/support/flipbook.js` turns per-step frames (`flipbook(page, testInfo, journey).step(label)`) into animated PNGs.

Production image: `docker build -f server/Dockerfile -t overlander-server .` from the repository root (the server compiles `contracts/`); `E2E_IMAGE=overlander-server server/e2e/run.sh` runs the journeys against it.

## The smallest complete change

Adapted from [Ponytail](https://github.com/dietrichgebert/ponytail) (MIT, Dietrich Gebert). These rules are not advice: every change follows them, and there is no exception for being in a hurry, for code a generator produced, or for an item an issue lists.

Read the task and every piece of code it touches first: callers, tests, fixtures, config, the contract. That list is the scope; features nobody asked for are not. Then, for **each thing the change adds** (module, function, route, endpoint, column, config key, env var, dependency, CI job or action, option), take the first option that fully works:

1. Does it need to exist at all? Leave out options and flexibility nobody asked for, and say in one line what you left out.
2. Does the codebase already have it (a context function, component, helper, pattern)? Use it the way the surrounding code does.
3. Does Elixir/OTP, Phoenix or the browser already do it? Use that.
4. Does an installed dependency do it? Use it. Never add a dependency for a few lines.
5. Only then write the minimum code that works, in the structure the codebase already has.

- No wrappers, abstractions, config or "for later" code without a caller today.
- Fixing a bug: find every caller of what you touch and fix the root cause once.
- Moved or merged code keeps its validation and error handling.
- Never trimmed for size: validation at trust boundaries (the hub's WebSocket, HTTP, forms), handling that prevents data loss (the outbox, the dedupe), security, accessibility, and the calibration real hardware needs.
- A known limit you accept on purpose gets a one-line comment `shortcut: <the limit>, <when to revisit>` and an issue on the board.
- End every report with what you skipped or did not check, and any risk the owner should know.
- An issue's checklist describes outcomes to reach, not code to write. An item that fails step 1 is dropped, and the PR says so. When writing issues, state the outcome ("Fly can tell when a machine is ready"), not the mechanism ("add `GET /healthz`").
- The PR's "Smallest change" section lists every added thing with the step where it stopped and why the earlier steps do not cover it; "Left out or not verified" lists what step 1 dropped and what was not checked. The `pr-body` check (a required check) fails without them; it checks the form, and `/code-review` judges whether each reason holds. If an item cannot be justified there, it comes out of the change.

## Definition of done

1. The change answers one issue; the PR says `Closes #N`.
2. Tests for the acceptance criteria exist and were seen failing before the fix when it is a bug.
3. All checks in the table pass; no new warnings.
4. The PR has a filled-in "Validation" section (see `.github/pull_request_template.md`):
   - **UI changes:** a Playwright journey in `server/e2e/tests/` covers it (desktop and/or phone) and the PR links the before × after screenshots and flipbooks from the CI comment. Record a flipbook step at each state a reviewer should see. Run locally with `server/e2e/run.sh`.
   - **Backend-only changes:** contract tests. Add or update examples in `contracts/examples/` (valid and invalid); hub and server run the same corpus.
5. `/code-review` (or an independent reviewer) ran on the diff and its findings were fixed or answered.
6. The PR's "Smallest change" and "Left out or not verified" sections are filled in and the `pr-body` check passes.
7. The app README (module map, run instructions) and `CHANGELOG.md` reflect the change.

Report what was run and what was not. Never claim a check that did not run.

## Contracts

- `contracts/message.schema.json` is shared by hub and server. A change there needs tests on both sides in the same PR, and new examples in `contracts/examples/message/`.
- Readings are identified by `(device, stream, seq)`. `stream` changes on reinstall; never key on `(device, seq)` alone.
- Hub uplink: one WebSocket, channel `readings`, one `reading` push per envelope; the hub deletes from its outbox only after the server's reply (ADR 0004).

## Conventions

- Branch per issue (`feat/…`, `fix/…`, `docs/…`), Conventional Commits, PR into `main`. Do not push to `main`.
- Code, comments, commit messages, repo docs, issues and PR titles/descriptions in English.
- URL paths and API endpoints in English (`/trips`, `/sign-in`, `/api/overland`); only the text on screen is translated.
- UI text goes through Gettext with English msgids (`gettext("Save")`, validation messages with `dgettext_noop("errors", ...)`). After adding or changing text run `mix gettext.extract --merge` in `server/` and fill **pt_BR and es** in the same PR (the files carry no line numbers and sort by msgid, so moving code needs no update and a conflict in them is rare: resolve it by keeping both sides and running the same command); `en` uses the msgid. Default locale is pt_BR; a person's saved choice, then `Accept-Language`, decide the rest (`OverlanderWeb.Locale`).
- Requirement ids in issues and comments (`AD-01`, `TR-03`) refer to the private technical plan; the issue text has what you need.
- Sources are read-only: no command that changes the car, the power station or the cameras (FD-01).
- One supervised process per source in the hub; every source has a fake for tests (CD-05).
- Prefer the existing library choices (Slipstream on the hub, JSV, Exqlite, Wax, Oban when it lands). Ask before adding a dependency.
- A decision that changes architecture or a contract gets an ADR in `docs/adr/`.

## Environment notes

- Elixir 1.20 / OTP 28. Hooks need `jq` and `bash`.
- Server-only Phoenix guidance for agents lives in `server/AGENTS.md` (imported by `server/CLAUDE.md`).
