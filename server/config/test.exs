import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :overlander, Overlander.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "overlander_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :overlander, OverlanderWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "q0AiZ2FOdMMCQ5htdmh1wt1Q50W/L0yaBA6dhfeSWhv+t6g1dN5dxFwN628+d3XU",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Trip state changes are driven by the tests themselves.
config :overlander, :trip_autostart, false

# Alert rules are evaluated by the tests themselves.
config :overlander, :alert_evaluator, false

# Searches and routes never leave the machine: tests that need them start a
# fake (Overlander.FakeNominatim, Overlander.FakeOsrm,
# Overlander.FakeOverpass) and point these at it, for themselves only
# (Overlander.Config); anything else is refused.
config :overlander, :nominatim_url, "http://127.0.0.1:9/search"
config :overlander, :osrm_url, "http://127.0.0.1:9"
config :overlander, :overpass_url, "http://127.0.0.1:9/api/interpreter"

# The fakes need no second between requests, as Nominatim and OSRM do; the
# tests of that limit set their own (Overlander.Config).
config :overlander, :request_interval_ms, 0

# Google Maps short links likewise (Overlander.FakeShortLink).
config :overlander, :maps_short_link_url, "http://127.0.0.1:9"

# Jobs are only inserted; tests run them with Oban.Testing.
config :overlander, Oban, testing: :manual

# Pushover is never reached: tests that send start Overlander.FakePushover,
# which points this at itself; anything else is refused.
config :overlander, :pushover,
  url: "http://127.0.0.1:9/1/messages.json",
  app_token: "test-app-token"

# Telegram likewise: tests that talk to it start Overlander.FakeTelegram.
config :overlander, :telegram,
  url: "http://127.0.0.1:9",
  bot_token: "test-bot-token"
