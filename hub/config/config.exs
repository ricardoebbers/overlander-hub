import Config

config :hub,
  # Start Hub.Pipeline with the application (false in test).
  autostart: true,
  # Envelope `device`, MQTT topic segment and client id (`hub-<device>`).
  device_id: "dev-hub",
  # SQLite lives here (hub.db). Relative to the hub's working directory.
  data_dir: "data",
  # Hub.Publisher.Mqtt or Hub.Publisher.Memory.
  publisher: Hub.Publisher.Mqtt,
  mqtt: [host: "localhost", port: 1883, publish_timeout_ms: 5_000],
  heartbeat_interval_ms: 30_000,
  # Hub.Uplink: up to max_inflight messages awaiting PUBACK (1 = one at a
  # time); a PUBACK missing after ack_timeout_ms counts as a failure.
  uplink: [
    max_inflight: 32,
    ack_timeout_ms: 10_000,
    idle_ms: 1_000,
    backoff_min_ms: 500,
    backoff_max_ms: 30_000
  ],
  # [{SourceModule, opts}]; opts may set :interval_ms and :name.
  sources: [],
  # Hub.Replay options; when set, the replay REPLACES :sources (no hardware).
  replay: nil

import_config "#{config_env()}.exs"
