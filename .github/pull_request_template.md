Closes #

## What changes

<!-- One or two sentences: what the user or the system can do now. -->

## Validation

<!-- Mandatory. Keep what applies, delete the rest. -->

### Visual (something changes on screen)

- [ ] Journey covered in `server/e2e/tests/` (desktop and/or phone).
- [ ] The CI comment "Visual validation (e2e)" shows before × after screenshots and step-by-step flipbooks for this change; link the ones that matter below:

<!-- e.g. ![trip reordered](https://raw.githubusercontent.com/.../desktop-trip-reordered.png) -->

### Contract (backend only, nothing changes on screen)

- [ ] Contract affected: <!-- MQTT envelope, phone feed, trip export… -->
- [ ] Examples in `contracts/examples/` added or updated (valid and invalid).
- [ ] Hub and server pass the same corpus (`contract_examples_test.exs`, `examples_test.exs`).

## Checks

- [ ] `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix credo --strict`, `mix test` in the app(s) changed
- [ ] No real trip data (route, places, dates, names, plate, photos) in code, tests, screenshots or text

## Left out or not verified

<!-- Deliberate shortcuts (with an issue), risks, what could not be tested. -->
