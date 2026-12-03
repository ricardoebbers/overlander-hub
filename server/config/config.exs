# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :overlander,
  ecto_repos: [Overlander.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :overlander, OverlanderWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: OverlanderWeb.ErrorHTML, json: OverlanderWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Overlander.PubSub,
  live_view: [signing_salt: "jQDtIVPS"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  overlander: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  overlander: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# UI languages (#41): Brazilian Portuguese by default, plus Spanish and English.
# msgids are English, so "en" needs no translations.
# Keep in sync with Overlander.Locales.
config :overlander, OverlanderWeb.Gettext, default_locale: "pt_BR", locales: ~w(pt_BR es en)

# IANA time zones (trip departure is local to the origin; AD-10, AD-11).
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Passkeys (WebAuthn). The origin must be exactly the URL people open.
config :overlander, :webauthn, origin: "http://localhost:4000", rp_id: :auto

# Address search for trip stops (Overlander.Trips.PlaceSearch). NOMINATIM_URL
# overrides it at boot; the browser journeys point it at a local fake.
config :overlander, :nominatim_url, "https://nominatim.openstreetmap.org/search"

# The road between a leg's stops (Overlander.Trips.RoadRoute): the public OSRM
# demo server. OSRM_URL overrides it at boot; the browser journeys point it at
# a local fake.
config :overlander, :osrm_url, "https://router.project-osrm.org"

# Towns and lodgings along a planned trip's road (Overlander.Trips.Overpass): the
# main public Overpass API server. OVERPASS_URL overrides it at boot; the
# browser journeys point it at a local fake.
config :overlander, :overpass_url, "https://overpass-api.de/api/interpreter"

# Where a Google Maps short link is requested (Overlander.Trips.MapsLink):
# Google's own host. MAPS_SHORT_LINK_URL overrides it at boot; the browser
# journeys point it at a local fake.
config :overlander, :maps_short_link_url, "https://maps.app.goo.gl"

# Job queue (ADR 0006): notification deliveries with retries, and the road
# between a leg's stops, one at a time (OSRM's usage policy). Pruner drops
# finished jobs after a minute (the delivery log and the legs keep the
# history); Lifeline puts back jobs left running by a machine that stopped
# mid-send.
config :overlander, Oban,
  repo: Overlander.Repo,
  queues: [notifications: 5, routes: 1],
  pruner: Oban.Pruner,
  lifeline: [rescue_after: {5, :minutes}]

# Notifications through Pushover (Overlander.Notifications.Pushover).
# PUSHOVER_APP_TOKEN and PUSHOVER_URL override these at boot; without a token
# nothing is sent.
config :overlander, :pushover,
  url: "https://api.pushover.net/1/messages.json",
  app_token: nil

# Notifications through the owner's Telegram bot (Overlander.Notifications.Telegram).
# TELEGRAM_BOT_TOKEN and TELEGRAM_URL override these at boot; without a token
# Telegram is not offered.
config :overlander, :telegram,
  url: "https://api.telegram.org",
  bot_token: nil

# How long each source may stay silent before its health tile turns stale.
config :overlander, :health_stale_after_seconds, %{
  "hub" => 90,
  "starlink" => 30,
  "bluetti" => 90,
  "obd" => 10,
  "imu" => 10,
  "iphone" => 300,
  "im4c" => 60,
  "dashcam" => 900
}

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
