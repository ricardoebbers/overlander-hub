import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/overlander start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :overlander, OverlanderWeb.Endpoint, server: true
end

config :overlander, OverlanderWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if nominatim_url = System.get_env("NOMINATIM_URL") do
  config :overlander, :nominatim_url, nominatim_url
end

if osrm_url = System.get_env("OSRM_URL") do
  config :overlander, :osrm_url, osrm_url
end

if overpass_url = System.get_env("OVERPASS_URL") do
  config :overlander, :overpass_url, overpass_url
end

if maps_short_link_url = System.get_env("MAPS_SHORT_LINK_URL") do
  config :overlander, :maps_short_link_url, maps_short_link_url
end

# Notifications (Overlander.Notifications.Pushover): the owner's Pushover
# application token, a Fly secret. The browser journeys point the URL at a fake.
if pushover_token = System.get_env("PUSHOVER_APP_TOKEN") do
  config :overlander, :pushover,
    url: System.get_env("PUSHOVER_URL", "https://api.pushover.net/1/messages.json"),
    app_token: pushover_token
end

# Notifications (Overlander.Notifications.Telegram): the owner's bot token from
# BotFather, a Fly secret. The browser journeys point the URL at a fake.
if telegram_token = System.get_env("TELEGRAM_BOT_TOKEN") do
  config :overlander, :telegram,
    url: System.get_env("TELEGRAM_URL", "https://api.telegram.org"),
    bot_token: telegram_token
end

if config_env() == :dev do
  # The browser journeys (e2e/run.sh) shorten the minute a critical alert waits
  # for an answer before it moves on; production always waits real minutes.
  if escalation_minute_ms = System.get_env("ESCALATION_MINUTE_MS") do
    config :overlander, :escalation_minute_ms, String.to_integer(escalation_minute_ms)
  end

  # Reload browser tabs when matching files change.
  config :overlander, OverlanderWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/overlander_web/router\.ex$"E,
        ~r"lib/overlander_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  # The URL people open. On Fly it is https on 443 behind Fly's proxy; a local
  # run of the image (server/e2e/run.sh with E2E_IMAGE) sets PUBLIC_URL to
  # plain http on its port instead.
  public_url =
    URI.parse(
      System.get_env("PUBLIC_URL") ||
        "https://" <> (System.get_env("PHX_HOST") || raise("PHX_HOST is missing"))
    )

  if public_url.scheme not in ~w(http https) or public_url.host in [nil, ""] do
    raise "PUBLIC_URL must look like https://host[:port], got: #{URI.to_string(public_url)}"
  end

  # Passkeys are bound to the exact origin.
  config :overlander, :webauthn,
    origin:
      URI.to_string(%URI{scheme: public_url.scheme, host: public_url.host, port: public_url.port}),
    rp_id: :auto

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :overlander, Overlander.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6,
    # Fly Managed Postgres: the Developer plan pauses after 15 min without
    # connections and takes up to 25 s to wake; its proxy closes connections
    # after 10 min, so the pool recycles them first, staggered.
    connect_timeout: 30_000,
    max_lifetime: 540_000..600_000

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  # Daily database backup (Overlander.Backup, infra/README.md). `fly storage
  # create` sets the bucket's variables; the owner sets the certificate. Until
  # all are set, each hourly attempt logs what is missing.
  bucket = System.get_env("BUCKET_NAME")
  endpoint = System.get_env("AWS_ENDPOINT_URL_S3")

  config :overlander, Overlander.Backup,
    # Virtual-hosted style (https://BUCKET.host), the S3 clients' default.
    bucket_url:
      bucket && endpoint &&
        URI.to_string(%{
          URI.parse(endpoint)
          | host: bucket <> "." <> URI.parse(endpoint).host,
            path: nil
        }),
    access_key_id: System.get_env("AWS_ACCESS_KEY_ID"),
    secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
    region: System.get_env("AWS_REGION", "auto"),
    recipient_cert: System.get_env("BACKUP_RECIPIENT_CERT"),
    # Days a backup is kept, at least 30 (the newest 7 always are). Not a
    # whole number: nothing is deleted and each tick logs why, rather than the
    # app not booting.
    retention_days:
      (case Integer.parse(System.get_env("BACKUP_RETENTION_DAYS", "90")) do
         {days, ""} -> days
         _ -> nil
       end)

  config :overlander, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :overlander, OverlanderWeb.Endpoint,
    url: [host: public_url.host, port: public_url.port, scheme: public_url.scheme],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :overlander, OverlanderWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :overlander, OverlanderWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
