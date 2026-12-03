# 10. People sign in with passkeys only, after a single-use invite

Date: 2026-12-03

## Status

Accepted. Recorded after the fact: decided in #6 ("No passwords", US-01..US-03, SG-01) and built in commit ecde254.

## Context

The server shows where the car is and who is travelling, so only invited people may see it. The people who follow along are family and friends, on their own phones, sometimes signing in for the first time while the car is already on the road. A password would be one more thing for them to forget and for the server to store, reset and protect from guessing; there is no e-mail sender to reset one with.

## Decision

- **No passwords.** A person joins through a single-use invite link, valid for 72 hours, and creates a passkey (WebAuthn, verified with Wax). From then on the passkey signs them in.
- **The owner holds the door.** Only the owner invites (with a template that sets the access profile), changes profiles, suspends or removes people, and issues a link that adds a passkey on a new device, e.g. after a lost phone. Suspending or removing someone ends their sessions and disconnects their open screens at once.
- **The first owner** gets their invite link from the console (`mix overlander.invite_owner`, or `Overlander.Accounts.create_owner_invite/0` inside a release), once.
- **The server stores no secret a person types.** Invite and session tokens are kept as hashes, passkeys as public keys.

## Consequences

- No password storage, reset flow or guessing to defend against.
- Passkeys need a secure origin: the server's public URL (`PHX_HOST` or `PUBLIC_URL`) must be the one people open, and a change of domain (#61) means new passkeys, since a passkey is bound to its domain.
- Someone who loses every device with a passkey cannot get back in alone: the owner sends a new device link.
- Tests sign real WebAuthn responses with a software authenticator, and the browser journeys use Chromium's virtual authenticator.
