# Contributing

Thanks for helping. This is a small personal project, so the process is light.

## Where work is tracked

- **Board:** [Overlander project](https://github.com/users/ricardoebbers/projects/4). Columns follow the issue: new issues land in *Todo*, closed issues and merged PRs move to *Done*. Drag a card to *In Progress* when you pick it up.
- **Issues** hold one feature or bug each. Milestones match the planned releases (v0.1 → v1.0).
- Plan references such as `AD-01` or `TR-03` point to requirement ids in the private technical plan; the issue text carries what you need.

## Workflow

1. Pick an issue (or open one) and say you're on it.
2. Branch from `main`: `feat/<short-name>`, `fix/<short-name>`, `docs/<short-name>`.
3. Open a PR with `Closes #<issue>` in the description and fill in the template's **Validation** section: before × after screenshots and flipbooks for UI changes (the e2e job comments them on the PR), contract tests for backend-only changes. CI must be green.
   Fill in **Smallest change** too: every thing the PR adds (module, route, column, config, dependency, CI job…) with the step of the ladder in `CLAUDE.md` where it stopped (1 not needed · 2 already in the codebase · 3 Elixir/Phoenix/browser · 4 installed dependency · 5 new code) and why the earlier steps do not cover it. That applies to items the issue lists as well. The `pr-body` check fails while this section or "Left out or not verified" is missing or unfilled, and re-runs when you edit the description.
4. Issues, PR titles and descriptions are in English. The UI speaks Brazilian Portuguese (default), Spanish and English: wrap new text in `gettext`, run `mix gettext.extract --merge` in `server/` and fill the pt_BR and es translations in the same PR.
5. Commits follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat(server): …`, `fix(hub): …`).
6. A decision that changes the architecture or a contract gets an ADR in `docs/adr/`.

## Before your first commit

```sh
pipx install pre-commit      # or: uv tool install pre-commit
pre-commit install
```

## No real trip data, ever

The repository must never contain the real route, stops, dates, lodgings, bookings, contacts, names, plate, recordings or photos, in any form (code, tests, fixtures, issues, PRs, screenshots). Use made-up data: coordinates in open ocean, generic names.

Guards in place: `data/` is git-ignored, gitleaks runs in pre-commit and CI, and `scripts/check-trip-words.sh` blocks words listed in `~/.config/overlander-hub/trip-words.txt` (kept outside the repo, one word per line).

## Validation: every PR shows how it was checked

The PR template's **Validation** section is mandatory. Which kind depends on the change:

| The change… | Validation | How |
| --- | --- | --- |
| shows up in the browser | **Visual**: a Playwright journey covers it | Add or extend a test in `server/e2e/tests/`. Run `server/e2e/run.sh` locally (`npm ci` in `server/e2e` once). Call `flip.step("label")` at each state worth seeing. On the PR, the `e2e` job comments a main × this-PR table of screenshots and an animated flipbook per journey; link the ones that matter in the PR text. |
| is backend only (hub uplink, phone feed, schemas, hub) | **Contract**: hub and server agree on the same examples | Add valid and invalid examples to `contracts/examples/`; both apps' test suites load them. |
| touches both | both | |

Screenshots and recordings are public: use made-up data only.

## Checks

Each app has its own commands; CI runs the same ones, but only for the areas a PR touches (`.github/scripts/changed-areas.sh`): a docs-only PR runs just the hygiene job (gitleaks, schemas, shellcheck). Pushes to `main` run everything.

| App | Commands |
| --- | --- |
| `hub/` | `mix format --check-formatted && mix compile --warnings-as-errors && mix credo --strict && mix test` |
| `server/` | same, with PostgreSQL running |
| `server/e2e/` | `./run.sh` (PostgreSQL running; uses its own database `overlander_e2e` and port 4100) |

## Docs

Project documentation lives in [`docs/`](docs/) and in each app's README, so it is reviewed with the code it describes.
