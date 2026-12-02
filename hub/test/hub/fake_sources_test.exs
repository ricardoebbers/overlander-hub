defmodule Hub.Sources.FakeTest do
  use ExUnit.Case, async: true

  alias Hub.Message
  alias Hub.Sources.Fake

  @fakes [
    {Fake.Starlink, "starlink", "starlink.status", ~w(online latency_ms obstruction_pct gps)},
    {Fake.Bluetti, "bluetti", "bluetti.status", ~w(soc_pct input_w output_w)},
    {Fake.Obd, "obd", "obd.snapshot", ~w(speed_kmh hv_battery_pct rpm fuel_pct voltage_v)},
    {Fake.Imu, "imu", "imu.summary", ~w(ax ay az gx gy gz)}
  ]

  defp run(module, opts, n) do
    {:ok, state} = module.init(opts)

    {results, _} =
      Enum.map_reduce(1..n, state, fn _, st ->
        case module.poll(st) do
          {:ok, readings, st} -> {{:ok, readings}, st}
          {:error, reason, st} -> {{:error, reason}, st}
        end
      end)

    results
  end

  for {module, source, type, keys} <- @fakes do
    describe inspect(module) do
      test "same seed, same readings" do
        assert run(unquote(module), [seed: 7], 20) == run(unquote(module), [seed: 7], 20)
        refute run(unquote(module), [seed: 7], 20) == run(unquote(module), [seed: 8], 20)
      end

      test "readings carry the expected fields and make valid envelopes" do
        assert unquote(module).source_id() == unquote(source)

        for {:ok, [{type, data}]} <- run(unquote(module), [seed: 3], 30) do
          assert type == unquote(type)
          assert data |> Map.keys() |> Enum.sort() == Enum.sort(unquote(keys))

          assert {:ok, _} =
                   Message.build(
                     source: unquote(source),
                     device: "t1",
                     stream: "s0000000",
                     seq: 0,
                     type: type,
                     data: data
                   )
        end
      end

      test "fail_every simulates failures" do
        results = run(unquote(module), [fail_every: 3], 6)
        assert Enum.at(results, 2) == {:error, :simulated_failure}
        assert Enum.at(results, 5) == {:error, :simulated_failure}
        assert match?({:ok, _}, Enum.at(results, 0))
      end
    end
  end

  test "fake values stay plausible" do
    for {:ok, [{_, d}]} <- run(Fake.Obd, [seed: 9], 200) do
      assert d["speed_kmh"] in 0..130
      assert d["rpm"] >= 0
      assert d["fuel_pct"] >= 0 and d["fuel_pct"] <= 100
      assert d["hv_battery_pct"] >= 0 and d["hv_battery_pct"] <= 100
      assert d["voltage_v"] >= 13.6 and d["voltage_v"] <= 14.4
    end

    for {:ok, [{_, d}]} <- run(Fake.Bluetti, [seed: 9], 200) do
      assert d["soc_pct"] >= 5 and d["soc_pct"] <= 100
    end
  end
end
