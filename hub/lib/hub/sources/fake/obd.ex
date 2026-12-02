defmodule Hub.Sources.Fake.Obd do
  @moduledoc """
  Fake OBD-II reader for a hybrid. Each poll builds the raw ELM327 replies
  a real adapter would send (via `Hub.Obd.Elm327.encode/3`) and decodes them
  with `Hub.Obd.Elm327`, so the decoder runs on every fake reading.

  One `obd.snapshot` reading per poll: `speed_kmh`, `rpm`, `fuel_pct`,
  `voltage_v`, `hv_battery_pct`. Options: `:seed`, `:fail_every`.
  """

  @behaviour Hub.Source

  alias Hub.Obd.Elm327
  alias Hub.Sources.Fake

  @fields [
    {"0D", "speed_kmh", 0},
    {"0C", "rpm", 0},
    {"2F", "fuel_pct", 1},
    {"42", "voltage_v", 3},
    {"5B", "hv_battery_pct", 1}
  ]

  @impl true
  def source_id, do: "obd"

  @impl true
  def default_interval_ms, do: 2_000

  @impl true
  def init(opts) do
    {:ok, opts |> Fake.init() |> Map.merge(%{speed: 60.0, fuel: 200.0, hv: 150.0})}
  end

  @impl true
  def poll(state) do
    case Fake.tick(state) do
      {:fail, state} ->
        {:error, :simulated_failure, state}

      {:ok, state} ->
        {bytes, state} = bytes(state)

        data =
          Map.new(@fields, fn {pid, key, digits} ->
            {:ok, %{value: value}} = pid |> Elm327.encode(bytes[pid]) |> Elm327.decode()
            {key, round_to(value, digits)}
          end)

        {:ok, [{"obd.snapshot", data}], state}
    end
  end

  defp bytes(state) do
    {speed, state} = Fake.walk(state, state.speed, 4, 0, 130, 0)
    {fuel, state} = Fake.walk(state, state.fuel - 0.05, 0.1, 0, 255, 1)
    {hv, state} = Fake.walk(state, state.hv, 3, 0, 255, 1)
    {rpm_jitter, state} = Fake.integer(state, 0, 300)
    {mv, state} = Fake.integer(state, 13_600, 14_400)

    rpm4 = round(max(speed * 30 + rpm_jitter, 700) * 4)

    bytes = %{
      "0D" => [round(speed)],
      "0C" => [div(rpm4, 256), rem(rpm4, 256)],
      "2F" => [round(fuel)],
      "42" => [div(mv, 256), rem(mv, 256)],
      "5B" => [round(hv)]
    }

    {bytes, %{state | speed: speed, fuel: fuel, hv: hv}}
  end

  defp round_to(value, 0), do: round(value)
  defp round_to(value, digits), do: Float.round(value * 1.0, digits)
end
