# 4. The hub sends readings to the server over a WebSocket, not MQTT

Date: 2026-12-02

## Status

Accepted. Replaces the MQTT transport in `contracts/README.md`, and the Mosquitto app and the Tailscale link for telemetry in [ADR 0002](0002-deploy-on-fly.md). SG-02 changes from "MQTT never on the public internet" to "the uplink only over TLS, with a revocable ingest token per device".

## Context

The plan put Mosquitto between the hub and the server, reachable only over Tailscale; ADR 0002 moved it to its own Fly app with a volume and Tailscale inside. That is one more machine (the Fly Free plan allows three), a volume, broker users and ACLs, and Tailscale on the Pi, the MacBook and the broker.

What the broker did is already done elsewhere:

- **Holding readings while the server is down.** The hub keeps every reading in its SQLite outbox until the server acknowledges it, and resends in order after any failure. The server drops repeats by `(device, stream, seq)`.
- **Fan-out to other subscribers.** The server is the only consumer; consumers inside it use Phoenix PubSub.

The hub only publishes, so what it needs is one connection that carries readings in order and acknowledges each one after it is stored. Three ways were weighed:

| | Server side | Hub side | New dependency |
| --- | --- | --- | --- |
| MQTT, server as the endpoint | a hand-written listener for a subset of MQTT 3.1.1 on Tortoise311's internal packet modules, on its own TLS port | unchanged | none (no mature embeddable MQTT server exists for Elixir; `mqttx` is young) |
| HTTPS, batches | one `POST` endpoint | `Hub.Uplink` reworked around batches; seconds of latency | none (`:httpc`) |
| **WebSocket, Phoenix channel** | a socket and a channel, all protocol work done by Phoenix | a new `Hub.Publisher`; `Hub.Uplink` unchanged (push + reply works like QoS 1 PUBLISH + PUBACK) | Slipstream on the hub |

## Decision

- The hub opens one WebSocket to `/hub/websocket` on the server (`OverlanderWeb.HubSocket`) and joins the channel `readings`. Each envelope is a `"reading"` push whose payload is the envelope itself.
- **The reply is the acknowledgement.** `ok` goes out once the reading is stored (or was already stored). A reading that can never be stored (it breaks the contract or names another device) gets `error` with `rejected`, and the hub drops it, so one bad reading cannot block the outbox. Anything else (the database away) crashes the channel before replying; the hub gets no ack and resends.
- **Authentication:** the hub's ingest token goes in the `Sec-WebSocket-Protocol` header (Phoenix's `auth_token`), never in the URL. Unknown or revoked tokens are refused before the upgrade; the token's device is the only device the connection may send for; revoking a token closes the sockets open with it.
- **Transport:** the same HTTPS service Fly already runs for the app (TLS by Fly's proxy on 443). No extra port or service. The hub checks the certificate against the system's CA store.
- **Client:** Slipstream (Phoenix channels client on Mint), which already reconnects, rejoins and sends heartbeats.

## Consequences

- No broker app, volume, broker users, ACL files or Tailscale for telemetry. The server stays one machine. Tortoise311 leaves both apps.
- An ack now means "stored in Postgres", not "stored in a broker".
- Every server deploy closes the hub's socket for a few seconds; the outbox covers it.
- The uplink is reachable from the internet, like `/api/overland` already is: TLS and a revocable per-device token are the protection, and a frame is limited to 64 KB.
- Local development and end-to-end runs need no Mosquitto: the hub connects to `mix phx.server` directly.
- Lost: `mosquitto_sub` for watching traffic, and a broker as a meeting point for other consumers. If a consumer outside the server appears, this is revisited.
- Video (SRT, #17 and #47) is not part of this decision.
- Not verified until the first deploy: how Fly's proxy treats a WebSocket open for days (Phoenix's 30 s heartbeat keeps it busy), and the hub's TLS check against Fly's certificate.
