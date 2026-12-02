Closes #

## What changes

<!-- One or two sentences: what the user or the system can do now. -->

## Smallest change

<!-- Mandatory, checked by CI (CLAUDE.md, "The smallest complete change").
One item per thing this PR adds: module, function, route, endpoint, column,
config key, env var, dependency, CI job or action, option. Name the ladder step
where it stopped and why the steps before it do not cover it:
  1 not needed at all · 2 already in the codebase · 3 Elixir/OTP, Phoenix or the browser
  4 an installed dependency · 5 new code
Items listed in the issue go through the same ladder. Example:
- `Overlander.Release.migrate/0`: step 5, the release has no Mix and no task runs migrations.
Docs-only or nothing new: a single "- Nothing added: <why>". -->

## Validation

<!-- Mandatory. Keep what applies, delete the rest. -->

### Visual (something changes on screen)

- [ ] Journey covered in `server/e2e/tests/` (desktop and/or phone).
- [ ] The CI comment "Visual validation (e2e)" shows before × after screenshots and step-by-step flipbooks for this change; link the ones that matter below:

<!-- e.g. ![trip reordered](https://raw.githubusercontent.com/.../desktop-trip-reordered.png) -->

### Contract (backend only, nothing changes on screen)

- [ ] Contract affected: <!-- message envelope, hub uplink, phone feed, trip export… -->
- [ ] Examples in `contracts/examples/` added or updated (valid and invalid).
- [ ] Hub and server pass the same corpus (`contract_examples_test.exs`, `examples_test.exs`).

## Checks

- [ ] `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix credo --strict`, `mix test` in the app(s) changed
- [ ] No real trip data (route, places, dates, names, plate, photos) in code, tests, screenshots or text

## Left out or not verified

<!-- Mandatory, checked by CI. What step 1 dropped, deliberate shortcuts (with an issue), risks, what could not be tested. "Nothing." if so. -->
