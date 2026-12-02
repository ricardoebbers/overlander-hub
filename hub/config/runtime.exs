import Config

# Environment overrides for dev and prod. Credentials only ever come from the
# environment, never from this repository.
if config_env() != :test do
  if device = System.get_env("HUB_DEVICE_ID"), do: config(:hub, device_id: device)
  if dir = System.get_env("HUB_DATA_DIR"), do: config(:hub, data_dir: dir)

  mqtt =
    Application.get_env(:hub, :mqtt, [])
    |> then(&if(h = System.get_env("HUB_MQTT_HOST"), do: Keyword.put(&1, :host, h), else: &1))
    |> then(fn m ->
      if p = System.get_env("HUB_MQTT_PORT"),
        do: Keyword.put(m, :port, String.to_integer(p)),
        else: m
    end)
    |> then(
      &if(u = System.get_env("HUB_MQTT_USER"), do: Keyword.put(&1, :user_name, u), else: &1)
    )
    |> then(
      &if(pw = System.get_env("HUB_MQTT_PASSWORD"), do: Keyword.put(&1, :password, pw), else: &1)
    )

  config :hub, mqtt: mqtt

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
