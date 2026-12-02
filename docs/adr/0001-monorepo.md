# 1. One repository for everything

Date: 2026-12-02

## Status

Accepted

## Context

The system spans an Elixir collector, Python drivers, a Phoenix server, shared message schemas and the infrastructure that installs all of it. The message contract changes on both ends at once, and every device has to be rebuildable from scratch with one command.

## Decision

Keep hub, drivers, server, contracts, infrastructure, hardware notes and docs in a single git repository, with one CI pipeline and one release tag for the frozen trip build.

## Consequences

- A contract change and its hub and server sides land in the same commit and get tested together.
- CI has to filter jobs by path so a docs change does not rebuild the arm64 release.
- One tag pins the exact version installed on every device.
