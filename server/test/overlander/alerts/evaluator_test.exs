defmodule Overlander.Alerts.EvaluatorTest do
  use Overlander.DataCase, async: false

  import Overlander.AccountsFixtures
  import Overlander.EnvelopeFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Alerts.{Alert, Evaluator, Rule}
  alias Overlander.Telemetry

  @tag :capture_log
  test "checks every new reading and survives a failing one" do
    {owner, _} = owner_fixture()
    rule = Repo.get_by!(Rule, key: "power_station_low")
    {:ok, _} = Alerts.update_rule(Scope.for_user(owner), rule, %{min_duration_s: 0})
    pid = start_supervised!(Evaluator)

    # A reading the evaluator cannot handle is skipped, not a crash.
    send(pid, {:reading, %Telemetry.Reading{source: "bluetti", data: nil, ts: nil}})

    {:ok, :inserted, _} =
      Telemetry.ingest(
        envelope(%{
          "source" => "bluetti",
          "type" => "bluetti.status",
          "ts" => ts_ago(1),
          "data" => %{"soc_pct" => 8}
        })
      )

    _ = :sys.get_state(pid)
    assert [%Alert{severity: "critical", value: 8.0}] = Repo.all(Alert)
  end
end
