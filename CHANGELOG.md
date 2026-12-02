# Changelog

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [SemVer](https://semver.org/).

## [Unreleased]

### Added

- Monorepo layout, license, leak guards and draft contracts.
- Server: MQTT ingest validated against the contract, dedupe by `(device, stream, seq)`, health board.
- Hub: supervised sources with fakes, ELM327 decoder, SQLite outbox, MQTT uplink, heartbeat, replay.

### Changed

- Message contract v1 gains a required `stream` field, so a reinstalled device restarting its seq at 0 is not mistaken for duplicates.
