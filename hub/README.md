# hub

In-car collector. Elixir OTP release built for arm64 (Raspberry Pi 4/3B), with macOS as the standby collector.

- One supervised process per source; the supervision tree also feeds the health dashboard.
- Every source implements the `Source` behaviour and ships a fake for tests and demos.
- Offline queue in SQLite, drained in order to MQTT (QoS 1) when the link comes back.
- Python drivers from `../drivers` start and stop under MuonTrap ports.

Mix project not generated yet.
