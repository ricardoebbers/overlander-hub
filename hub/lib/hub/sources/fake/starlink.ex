defmodule Hub.Sources.Fake.Starlink do
  @moduledoc """
  Fake Starlink dish. One `starlink.status` reading per poll:
  `online`, `latency_ms`, `obstruction_pct` and `gps` (`lat`, `lon`).

  The position starts on an empty patch of ocean (`:start`, default
  `{0.0, -30.0}`) and drifts east. Options: `:seed`, `:fail_every`, `:start`.
  """

  @behaviour Hub.Source

  alias Hub.Sources.Fake

  @impl true
  def source_id, do: "starlink"

  @impl true
  def default_interval_ms, do: 5_000

  @impl true
  def init(opts) do
    {lat, lon} = Keyword.get(opts, :start, {0.0, -30.0})
    {:ok, opts |> Fake.init() |> Map.merge(%{lat: lat, lon: lon})}
  end

  @impl true
  def poll(state) do
    case Fake.tick(state) do
      {:fail, state} ->
        {:error, :simulated_failure, state}

      {:ok, state} ->
        {online_roll, state} = Fake.uniform(state, 0, 1)
        {latency, state} = Fake.uniform(state, 25, 90, 1)
        {obstruction, state} = Fake.uniform(state, 0, 4)
        {lat, state} = Fake.walk(state, state.lat, 0.0005, -60.0, 60.0, 5)
        lon = Float.round(state.lon + 0.002, 5)

        data = %{
          "online" => online_roll > 0.05,
          "latency_ms" => latency,
          "obstruction_pct" => obstruction,
          "gps" => %{"lat" => lat, "lon" => lon}
        }

        {:ok, [{"starlink.status", data}], %{state | lat: lat, lon: lon}}
    end
  end
end
