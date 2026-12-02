import Config

# Fake hardware, so `iex -S mix` runs anywhere. Set HUB_REPLAY to play a
# recording instead (see config/runtime.exs).
config :hub,
  sources: [
    {Hub.Sources.Fake.Starlink, seed: 1},
    {Hub.Sources.Fake.Bluetti, seed: 2},
    {Hub.Sources.Fake.Obd, seed: 3},
    {Hub.Sources.Fake.Imu, seed: 4}
  ]
