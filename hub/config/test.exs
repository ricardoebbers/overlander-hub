import Config

# Tests start Hub.Pipeline themselves with a temporary data dir.
config :hub,
  autostart: false,
  publisher: Hub.Publisher.Memory,
  data_dir: "tmp/test-data",
  sources: []

config :logger, level: :warning
