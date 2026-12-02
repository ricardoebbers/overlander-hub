import Config

# Environment overrides for dev and prod. Credentials only ever come from the
# environment, never from this repository.
if config_env() != :test do
  if device = System.get_env("HUB_DEVICE_ID"), do: config(:hub, device_id: device)
  if dir = System.get_env("HUB_DATA_DIR"), do: config(:hub, data_dir: dir)

  if url = System.get_env("HUB_SERVER_URL"), do: config(:hub, server: [url: url])
  if token = System.get_env("HUB_INGEST_TOKEN"), do: config(:hub, server: [token: token])

  if n = System.get_env("HUB_MAX_INFLIGHT"),
    do: config(:hub, uplink: [max_inflight: String.to_integer(n)])

  # HUB_REPLAY=sample plays the bundled recording; any other value is a path.
  # Uses its own key: `config` deep-merges keyword lists, so setting :sources
  # here would add to the configured sources instead of replacing them.
  case System.get_env("HUB_REPLAY") do
    nil -> :ok
    "sample" -> config :hub, replay: [loop: true]
    path -> config :hub, replay: [path: path, loop: true]
  end
end
