defmodule Overlander.AlertsTest do
  # Not async: at most one open alert per rule is a unique index, and tests
  # raising alerts for the same rule in parallel transactions would wait on it.
  use Overlander.DataCase, async: false

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Alerts.{Alert, Rule}
  alias Overlander.Telemetry.Reading
  alias Overlander.Trips

  @t0 ~U[2026-03-10 12:00:00.000000Z]

  setup do
    {owner, _} = owner_fixture()
    %{scope: Scope.for_user(owner), owner: owner}
  end

  defp rule(key), do: Repo.get_by!(Rule, key: key)

  # Power station rule from the migration: soc_pct below 20, critical below 10, for 120 s.
  defp soc(streaks, pct, after_s) do
    ts = DateTime.add(@t0, after_s)
    Alerts.evaluate(%Reading{source: "bluetti", data: %{"soc_pct" => pct}, ts: ts}, streaks, ts)
  end

  defp alerts, do: Repo.all(from a in Alert, order_by: a.id)

  # fuel_low applies on the road, car_battery_low parked; both read obd, for 60 s and 300 s.
  defp obd(streaks, data, after_s, base) do
    ts = DateTime.add(base, after_s)
    Alerts.evaluate(%Reading{source: "obd", data: data, ts: ts}, streaks, ts)
  end

  defp low_obd(base),
    do:
      %{}
      |> obd(%{"fuel_pct" => 5, "voltage_v" => 11}, 0, base)
      |> obd(%{"fuel_pct" => 5, "voltage_v" => 11}, 300, base)

  defp raised_keys, do: Enum.map(alerts(), &Repo.preload(&1, :rule).rule.key)

  describe "rules" do
    test "come with the migration and only the owner sees or tunes them", %{
      scope: scope,
      owner: owner
    } do
      keys = scope |> Alerts.list_rules() |> Enum.map(& &1.key)

      assert keys ==
               ~w(power_station_low phone_battery_low starlink_latency_high fuel_low car_battery_low)

      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)
      assert Alerts.list_rules(rscope) == []
      assert Alerts.get_rule(rscope, rule("fuel_low").id) == nil

      assert {:error, :forbidden} =
               Alerts.update_rule(rscope, rule("fuel_low"), %{enabled: false})
    end

    test "the critical threshold must be past the warning one", %{scope: scope} do
      assert {:error, cs} =
               Alerts.update_rule(scope, rule("power_station_low"), %{critical_at: 25})

      assert %{critical_at: ["must be lower than the warning threshold"]} = errors_on(cs)

      assert {:error, cs} =
               Alerts.update_rule(scope, rule("starlink_latency_high"), %{critical_at: 500})

      assert %{critical_at: ["must be higher than the warning threshold"]} = errors_on(cs)

      assert {:error, cs} =
               Alerts.update_rule(scope, rule("fuel_low"), %{min_duration_s: -1, warning_at: ""})

      assert %{min_duration_s: [_], warning_at: [_]} = errors_on(cs)

      assert {:ok, %Rule{warning_at: 30.0, critical_at: nil, min_duration_s: 0}} =
               Alerts.update_rule(scope, rule("power_station_low"), %{
                 warning_at: "30",
                 critical_at: "",
                 min_duration_s: "0"
               })
    end

    test "severity of a value" do
      below = rule("power_station_low")
      assert Rule.severity(below, 25) == nil
      assert Rule.severity(below, 20) == nil
      assert Rule.severity(below, 19.9) == "warning"
      assert Rule.severity(below, 9) == "critical"

      above = rule("starlink_latency_high")
      assert Rule.severity(above, 900) == "warning"
      assert Rule.severity(above, 5000) == "warning"
    end
  end

  describe "minimum duration" do
    test "a value must stay bad for the rule's duration" do
      streaks = %{} |> soc(15, 0) |> soc(15, 60)
      assert alerts() == []

      soc(streaks, 15, 120)
      assert [%Alert{severity: "warning", value: 15.0, raised_at: raised}] = alerts()
      assert raised == DateTime.add(@t0, 120)
    end

    test "a good value breaks the streak; a reading without the number does not" do
      no_soc = %Reading{source: "bluetti", data: %{"input_w" => 0}, ts: DateTime.add(@t0, 90)}

      %{}
      |> soc(15, 0)
      |> soc(50, 60)
      |> soc(15, 70)
      |> soc(15, 180)
      |> then(&Alerts.evaluate(no_soc, &1, no_soc.ts))

      assert alerts() == []

      %{} |> soc(15, 0) |> then(&Alerts.evaluate(no_soc, &1, no_soc.ts)) |> soc(15, 120)
      assert [%Alert{}] = alerts()
    end

    test "critical needs its own streak; a warning value breaks it" do
      %{} |> soc(15, 0) |> soc(5, 60) |> soc(15, 120) |> soc(5, 150) |> soc(5, 200)
      assert [%Alert{severity: "warning"}] = alerts()
    end

    test "a reading that is late but not a backlog still counts" do
      # Past the health board's freshness limit for bluetti (90 s), within 30 min.
      late = fn streaks, after_s ->
        reading = %Reading{
          source: "bluetti",
          data: %{"soc_pct" => 15},
          ts: DateTime.add(@t0, after_s)
        }

        Alerts.evaluate(reading, streaks, DateTime.add(@t0, after_s + 600))
      end

      %{} |> late.(0) |> late.(120)
      assert [%Alert{severity: "warning"}] = alerts()
    end

    test "disabled rules and stale readings raise nothing", %{scope: scope} do
      stale = %Reading{source: "bluetti", data: %{"soc_pct" => 5}, ts: @t0}
      later = DateTime.add(@t0, 3600)
      %{} |> then(&Alerts.evaluate(stale, &1, later)) |> soc(5, 3600)
      assert alerts() == []

      streaks = soc(%{}, 5, 0)
      {:ok, _} = Alerts.update_rule(scope, rule("power_station_low"), %{enabled: false})
      streaks = soc(streaks, 5, 300)
      assert alerts() == []

      # Switched back on, the streak starts over.
      {:ok, _} = Alerts.update_rule(scope, rule("power_station_low"), %{enabled: true})
      streaks = soc(streaks, 5, 400)
      assert alerts() == []
      soc(streaks, 5, 520)
      assert [%Alert{}] = alerts()
    end
  end

  describe "repeats" do
    setup %{scope: scope} do
      {:ok, _} = Alerts.update_rule(scope, rule("power_station_low"), %{min_duration_s: 0})
      Alerts.subscribe()
      :ok
    end

    test "not again within 30 minutes unless worse" do
      streaks = soc(%{}, 15, 0)
      assert_receive {:alert, %Alert{severity: "warning", id: id}}

      streaks = soc(streaks, 14, 29 * 60)
      refute_receive {:alert, _}

      streaks = soc(streaks, 14, 30 * 60)
      assert_receive {:alert, %Alert{id: ^id, severity: "warning", value: 14.0}}

      soc(streaks, 5, 31 * 60)
      assert_receive {:alert, %Alert{id: ^id, severity: "critical", value: 5.0}}
      assert [%Alert{raised_at: @t0}] = alerts()
    end

    test "a repeat reports the current severity, even when it is better" do
      streaks = soc(%{}, 5, 0)
      assert_receive {:alert, %Alert{severity: "critical", id: id}}

      soc(streaks, 15, 30 * 60)
      assert_receive {:alert, %Alert{id: ^id, severity: "warning", value: 15.0}}
    end

    test "\"I'm fine\" keeps it quiet until it gets worse", %{scope: scope} do
      streaks = soc(%{}, 15, 0)
      assert_receive {:alert, %Alert{id: id}}

      assert {:ok, %Alert{acknowledged_at: %DateTime{}}} = Alerts.acknowledge(scope, id)
      assert_receive {:alert, %Alert{id: ^id}}
      assert {:error, :unchanged} = Alerts.acknowledge(scope, id)

      streaks = soc(streaks, 15, 3 * 3600)
      refute_receive {:alert, _}

      soc(streaks, 5, 3 * 3600 + 1)
      assert_receive {:alert, %Alert{id: ^id, severity: "critical", acknowledged_at: nil}}
    end

    test "after \"Resolved\", a new alert waits 30 minutes unless worse", %{scope: scope} do
      streaks = soc(%{}, 15, 0)
      assert_receive {:alert, %Alert{id: first}}
      assert {:ok, %Alert{resolved_at: %DateTime{}}} = Alerts.resolve(scope, first)
      assert_receive {:alert, %Alert{id: ^first}}
      assert {:error, :unchanged} = Alerts.resolve(scope, first)
      assert Alerts.list_open(scope) == []

      streaks = soc(streaks, 15, 60)
      refute_receive {:alert, _}

      streaks = soc(streaks, 5, 120)
      assert_receive {:alert, %Alert{id: second, severity: "critical"}}
      assert second != first
      assert {:ok, _} = Alerts.resolve(scope, second)
      assert_receive {:alert, %Alert{id: ^second}}

      soc(streaks, 5, 120 + 30 * 60)
      assert_receive {:alert, %Alert{id: third}}
      assert [%Alert{id: ^third, rule: %Rule{key: "power_station_low"}}] = Alerts.list_open(scope)
    end

    test "only the owner answers alerts", %{scope: scope, owner: owner} do
      soc(%{}, 15, 0)
      assert_receive {:alert, %Alert{id: id}}
      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)

      assert {:error, :forbidden} = Alerts.acknowledge(rscope, id)
      assert {:error, :forbidden} = Alerts.resolve(rscope, id)
      assert Alerts.list_open(rscope) == []
      assert [%Alert{id: ^id}] = Alerts.list_open(scope)
    end
  end

  describe "road and parked rules follow the day plan" do
    test "parked without a trip in progress" do
      low_obd(@t0)
      assert raised_keys() == ["car_battery_low"]
    end

    test "on the road on a day with legs of a trip in progress", %{scope: scope} do
      trip = trip_fixture(scope, %{departure_date: DateTime.to_date(@t0)})
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.start_trip(scope, trip)

      low_obd(@t0)
      assert raised_keys() == ["fuel_low"]
    end

    test "parked on a driving day before its driving starts", %{scope: scope} do
      trip =
        trip_fixture(scope, %{
          departure_date: DateTime.to_date(@t0),
          time_zone: "America/Sao_Paulo"
        })

      # @t0 is 09:00 in the trip's time zone (UTC-3).
      {:ok, day} = Trips.add_day(scope, trip, %{drive_start: "10:00", drive_end: "18:00"})
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.start_trip(scope, trip)

      low_obd(@t0)
      assert raised_keys() == ["car_battery_low"]
    end
  end
end
