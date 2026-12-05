defmodule OverlanderWeb.AlertsLiveTest do
  # Not async: raising alerts for a rule waits on its one-open-alert index.
  use OverlanderWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Alerts.Rule
  alias Overlander.Repo
  alias Overlander.Telemetry.Reading
  alias OverlanderWeb.AlertsLive

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    rule = Repo.get_by!(Rule, key: "power_station_low")
    {:ok, rule} = Alerts.update_rule(scope, rule, %{min_duration_s: 0})
    %{scope: scope, rule: rule}
  end

  defp low_power_station(pct) do
    now = DateTime.utc_now()
    Alerts.evaluate(%Reading{source: "bluetti", data: %{"soc_pct" => pct}, ts: now}, %{}, now)
  end

  test "readers cannot open the alerts page", %{conn: conn, owner: owner} do
    {reader, _} = reader_fixture(owner)
    conn = log_in(recycle(conn), reader)
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/alerts")
  end

  test "shows alerts as they are raised, then I'm fine and Resolved", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(conn, ~p"/alerts")
    # The band first: green when nothing is open.
    assert has_element?(view, ~s(#no-open-alerts[data-level="green"]), "Nenhum alerta aberto")

    low_power_station(8)
    [alert] = Alerts.list_open(scope)
    assert has_element?(view, ~s(#alert-#{alert.id}[data-severity="critical"]), "8 %")
    refute has_element?(view, "#no-open-alerts")

    view |> element("#fine-#{alert.id}") |> render_click()
    assert has_element?(view, ~s(#alert-#{alert.id}[data-acknowledged="true"]))
    refute has_element?(view, "#fine-#{alert.id}")

    view |> element("#resolve-#{alert.id}") |> render_click()
    refute has_element?(view, "#alert-#{alert.id}")
    assert has_element?(view, "#no-open-alerts")
  end

  test "an alert's severity is an icon and a word as well as a colour", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, _} = live(conn, ~p"/alerts")

    low_power_station(15)
    [alert] = Alerts.list_open(scope)
    assert has_element?(view, ~s(#alert-#{alert.id}[data-severity="warning"] .hero-clock-mini))
    assert has_element?(view, "#alert-#{alert.id} .badge-warning", "Atenção")

    low_power_station(8)

    assert has_element?(
             view,
             ~s(#alert-#{alert.id}[data-severity="critical"] .hero-x-circle-mini)
           )

    assert has_element?(view, "#alert-#{alert.id} .badge-error", "Crítico")
  end

  test "the owner tunes a rule", %{conn: conn, rule: rule} do
    {:ok, view, _} = live(conn, ~p"/alerts")

    assert has_element?(
             view,
             "#rule-#{rule.id}",
             "Abaixo de 20 % (crítico abaixo de 10 %) por 0 s"
           )

    view |> element("#edit-rule-#{rule.id}") |> render_click()

    view
    |> form("#rule-form-#{rule.id}", rule: %{warning_at: "10", critical_at: "15"})
    |> render_submit()

    assert has_element?(view, "#rule-form-#{rule.id}", "deve ser menor que o limite de atenção")

    view
    |> form("#rule-form-#{rule.id}",
      rule: %{warning_at: "25", critical_at: "", min_duration_s: "600", enabled: "false"}
    )
    |> render_submit()

    refute has_element?(view, "#rule-form-#{rule.id}")

    assert has_element?(
             view,
             ~s(#rule-#{rule.id}[data-enabled="false"]),
             "Abaixo de 25 % por 10 min"
           )

    # Off is a state (grey, with its icon); when the rule applies is a fact (a tag).
    assert has_element?(view, "#rule-#{rule.id} .hero-minus-circle")
    assert has_element?(view, "#rule-#{rule.id}", "Desligada")
  end

  test "condition text" do
    rule = %Rule{
      field: "latency_ms",
      comparison: "above",
      warning_at: 800.0,
      critical_at: 1500.5,
      min_duration_s: 90
    }

    assert AlertsLive.condition(rule) == "Acima de 800 ms (crítico acima de 1500.5 ms) por 90 s"
  end
end
