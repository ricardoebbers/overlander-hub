# server/

Phoenix 1.8 guidance from the generator, kept as-is:

@AGENTS.md

Project-specific notes for this app:

- Contexts so far: `Accounts`, `Telemetry`, `Health`. Every function that changes someone else's data takes a `Scope` and checks `Scope.owner?/1`.
- Tokens (sessions, invites, ingest) are random; only their SHA-256 is stored.
- Passkey tests use `Overlander.FakeAuthenticator`, which signs real WebAuthn responses; do not stub `Wax`.
- LiveView routes live in `live_session` blocks with `OverlanderWeb.UserAuth` hooks; pass `current_scope` to `<Layouts.app>`.
