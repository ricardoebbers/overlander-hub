defmodule Hub.HealthTest do
  use ExUnit.Case, async: false

  alias Hub.Health

  setup do
    start_supervised!(Health)
    :ok
  end

  test "tracks status, last reading and last error per source" do
    Health.register("obd")
    assert %{status: :starting, readings: 0} = Health.get("obd")

    at = ~U[2026-01-01 00:00:00Z]
    Health.report_ok("obd", 2, at)
    assert %{status: :ok, last_reading_at: ^at, readings: 2} = Health.get("obd")

    Health.report_error("obd", :timeout, at)

    assert %{
             status: :error,
             last_error: :timeout,
             last_error_at: ^at,
             errors: 1,
             last_reading_at: ^at
           } =
             Health.get("obd")

    Health.report_ok("obd")
    Health.report_down("imu", :boom)

    assert %{"obd" => %{status: :ok, last_error: :timeout}, "imu" => %{status: :down}} =
             Health.snapshot()
  end

  test "register does not reset a known source" do
    Health.report_ok("obd", 1)
    Health.register("obd")
    assert %{status: :ok, readings: 1} = Health.get("obd")
  end
end
