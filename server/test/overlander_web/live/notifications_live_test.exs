defmodule OverlanderWeb.NotificationsLiveTest do
  @moduledoc """
  Notification setup on /account, for the owner and readers (#25, #144), and
  the delivery log on /alerts.
  """
  use OverlanderWeb.ConnCase, async: true
  use Oban.Testing, repo: Overlander.Repo

  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Alerts.Rule
  alias Overlander.Config
  alias Overlander.FakePushover
  alias Overlander.FakeTelegram
  alias Overlander.Notifications
  alias Overlander.Notifications.Deliver
  alias Overlander.Repo
  alias Overlander.Telemetry.Reading

  @key "uTesteTesteTesteTesteTeste1234"

  setup :log_in_owner

  test "the owner confirms a Pushover key with the code it receives", %{conn: conn} do
    FakePushover.start!()
    {:ok, view, _} = live(conn, ~p"/account")
    refute has_element?(view, "#confirm-form")

    view |> form("#channel-form", channel: %{address: "not-a-key"}) |> render_submit()
    assert has_element?(view, "#channel-form", "30 letras e números")
    refute_received {:pushover, _}

    view |> form("#channel-form", channel: %{address: @key}) |> render_submit()
    assert_receive {:pushover, %{"user" => @key, "message" => message}}
    [code] = Regex.run(~r/\d{6}/, message)

    wrong = if code == "000000", do: "111111", else: "000000"
    view |> form("#confirm-form", confirm: %{code: wrong}) |> render_submit()
    assert render(view) =~ "Código errado."

    view |> form("#confirm-form", confirm: %{code: code}) |> render_submit()
    assert has_element?(view, "#pushover-confirmed", "1234")
    refute has_element?(view, "#channel-form")

    view |> element("#remove-pushover") |> render_click()
    assert has_element?(view, "#channel-form")
  end

  test "Pushover's refusal is shown", %{conn: conn} do
    FakePushover.start!(fn _ -> {400, ~s({"errors":["user key is invalid"],"status":0})} end)
    {:ok, view, _} = live(conn, ~p"/account")

    view |> form("#channel-form", channel: %{address: @key}) |> render_submit()
    assert render(view) =~ "O Pushover recusou: user key is invalid"
    refute has_element?(view, "#confirm-form")
  end

  test "without a Pushover token the page says so", %{conn: conn} do
    Config.put(:pushover, Keyword.put(Config.fetch!(:pushover), :app_token, nil))

    {:ok, view, _} = live(conn, ~p"/account")
    assert has_element?(view, "#pushover-off")
    refute has_element?(view, "#channel-form")
  end

  test "the owner links Telegram by sending the bot the code shown", %{conn: conn} do
    updates = FakeTelegram.start!()
    {:ok, view, _} = live(conn, ~p"/account")
    refute has_element?(view, "#telegram-link")

    view |> element("#start-telegram") |> render_click()

    code =
      view |> element("#telegram-code") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

    assert code =~ ~r/\A[A-Za-z0-9_-]{22}\z/

    assert has_element?(
             view,
             ~s(#open-telegram[href="https://t.me/TesteOverlanderBot?start=#{code}"])
           )

    view |> element("#check-telegram") |> render_click()
    assert render(view) =~ "O bot ainda não recebeu o código."
    assert has_element?(view, "#telegram-code")

    FakeTelegram.message(updates, 100_200_300, "/start " <> code)
    view |> element("#check-telegram") |> render_click()
    assert has_element?(view, "#telegram-confirmed", "Vinculado")
    # Pushover can still be added next to it.
    assert has_element?(view, "#channel-form")
    refute has_element?(view, "#start-telegram")

    view |> element("#remove-telegram") |> render_click()
    assert render(view) =~ "Telegram removido."
    assert has_element?(view, "#start-telegram")
  end

  # Two tabs (#195): each sends a code; the one sent last works.
  test "a Pushover code replaced from another tab is told apart from a wrong one", %{conn: conn} do
    FakePushover.start!()
    {:ok, tab, _} = live(conn, ~p"/account")
    {:ok, other, _} = live(conn, ~p"/account")

    tab |> form("#channel-form", channel: %{address: @key}) |> render_submit()
    other |> form("#channel-form", channel: %{address: @key}) |> render_submit()

    [replaced, code] =
      for _ <- 1..2 do
        assert_receive {:pushover, %{"message" => message}}
        hd(Regex.run(~r/\d{6}/, message))
      end

    for view <- [tab, other] do
      view |> form("#confirm-form", confirm: %{code: replaced}) |> render_submit()
      assert render(view) =~ "Este código foi trocado por um mais novo."
    end

    tab |> form("#confirm-form", confirm: %{code: code}) |> render_submit()
    assert has_element?(tab, "#pushover-confirmed", "1234")
  end

  test "a Telegram code replaced from another tab says so, and links again", %{conn: conn} do
    updates = FakeTelegram.start!()
    {:ok, tab, _} = live(conn, ~p"/account")
    {:ok, other, _} = live(conn, ~p"/account")
    tab |> element("#start-telegram") |> render_click()
    other |> element("#start-telegram") |> render_click()

    tab |> element("#check-telegram") |> render_click()
    assert render(tab) =~ "Um código mais novo foi criado em outra aba ou dispositivo"
    refute has_element?(tab, "#telegram-code")
    assert has_element?(tab, "#start-telegram")
    # A stale "I sent it" from before the link closed checks nothing.
    render_click(tab, "check_telegram", %{})
    assert has_element?(tab, "#start-telegram")

    other |> element("#check-telegram") |> render_click()
    assert render(other) =~ "O bot ainda não recebeu o código."

    code =
      other
      |> element("#telegram-code")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()

    FakeTelegram.message(updates, 100_200_300, "/start " <> code)
    other |> element("#check-telegram") |> render_click()
    assert has_element?(other, "#telegram-confirmed", "Vinculado")
  end

  test "without a bot token Telegram is not offered", %{conn: conn} do
    Config.put(:telegram, Keyword.put(Config.fetch!(:telegram), :bot_token, nil))

    {:ok, view, _} = live(conn, ~p"/account")
    assert has_element?(view, "#channel-form")
    refute has_element?(view, "#telegram")
  end

  test "a waiting Telegram code stays on the page while Pushover is confirmed", %{conn: conn} do
    FakeTelegram.start!()
    FakePushover.start!()
    {:ok, view, _} = live(conn, ~p"/account")

    view |> element("#start-telegram") |> render_click()
    assert has_element?(view, "#telegram-code")

    view |> form("#channel-form", channel: %{address: @key}) |> render_submit()
    assert has_element?(view, "#telegram-code")
    assert has_element?(view, "#confirm-form")
  end

  # #88: one channel of each kind, in the person's order.
  test "the owner orders two channels and picks when an unanswered alert moves on", %{
    conn: conn,
    owner: owner
  } do
    scope = Scope.for_user(owner)
    confirm_pushover(scope)
    link_telegram(scope)
    {:ok, view, _} = live(conn, ~p"/account")

    assert has_element?(view, "#channels li:first-child#pushover-confirmed", "1.")
    assert has_element?(view, "#channels li:last-child#telegram-confirmed", "2.")
    assert has_element?(view, "#channel-order", "alerta crítico")
    refute has_element?(view, "#first-pushover")

    view |> element("#first-telegram") |> render_click()
    assert has_element?(view, "#channels li:first-child#telegram-confirmed", "1.")
    assert has_element?(view, "#first-pushover")
    refute has_element?(view, "#first-telegram")

    view
    |> form("#notification-settings-form", settings: %{escalate_after_min: "-1"})
    |> render_submit()

    assert has_element?(view, "#notification-settings-form", "deve ser maior ou igual a 0")

    view
    |> form("#notification-settings-form", settings: %{escalate_after_min: "0"})
    |> render_submit()

    assert Notifications.get_settings(scope).escalate_after_min == 0

    # Hours and minutes, shown back the same way (#232).
    view
    |> form("#notification-settings-form", settings: %{escalate_after_min: "1:30"})
    |> render_submit()

    assert Notifications.get_settings(scope).escalate_after_min == 90

    assert has_element?(
             view,
             ~s(#notification-settings-form input[name="settings[escalate_after_min]"][value="1:30"])
           )

    view |> element("#remove-telegram") |> render_click()
    refute has_element?(view, "#channel-order")
    assert has_element?(view, "#channels li:first-child#pushover-confirmed", "1.")
  end

  test "a reader orders channels too, and is not offered the alert wait", %{
    conn: conn,
    owner: owner
  } do
    {reader, _} = reader_fixture(owner)
    rscope = Scope.for_user(reader)
    confirm_pushover(rscope)
    link_telegram(rscope)
    {:ok, view, _} = live(log_in(recycle(conn), reader), ~p"/account")

    assert has_element?(view, "#channel-order", "As mensagens vão para o primeiro canal.")
    refute has_element?(view, ~s(input[name="settings[escalate_after_min]"]))
  end

  defp confirm_pushover(scope) do
    FakePushover.start!()
    {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
    assert_receive {:pushover, %{"message" => message}}
    {:ok, _} = Notifications.confirm(scope, hd(Regex.run(~r/\d{6}/, message)))
  end

  defp link_telegram(scope) do
    updates = FakeTelegram.start!()
    {:ok, %{code: code}} = Notifications.start_telegram(scope)
    FakeTelegram.message(updates, 100_200_300, code)
    {:ok, _} = Notifications.check_telegram(scope, code)
  end

  test "a linked Telegram stays removable after the bot token is unset", %{conn: conn} do
    updates = FakeTelegram.start!()
    {:ok, view, _} = live(conn, ~p"/account")
    view |> element("#start-telegram") |> render_click()

    code =
      view |> element("#telegram-code") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

    FakeTelegram.message(updates, 100_200_300, "/start " <> code)
    view |> element("#check-telegram") |> render_click()

    Config.put(:telegram, Keyword.put(Config.fetch!(:telegram), :bot_token, nil))

    {:ok, view, _} = live(conn, ~p"/account")
    assert has_element?(view, "#telegram-confirmed")
    view |> element("#remove-telegram") |> render_click()
    refute has_element?(view, "#telegram-confirmed")
  end

  test "the owner saves preferences and quiet hours", %{conn: conn, owner: owner} do
    {:ok, view, _} = live(conn, ~p"/account")

    view
    |> form("#notification-settings-form",
      settings: %{quiet_from: "22:00", quiet_until: "", time_zone: "America/Sao_Paulo"}
    )
    |> render_submit()

    assert has_element?(view, "#notification-settings-form", "informe os dois horários")

    # The zone is chosen from a list (#232); one the list lacks is still refused.
    assert has_element?(
             view,
             ~s(select[name="settings[time_zone]"] option[value="Pacific/Chatham"])
           )

    # A country's own place that is now a link to another zone is offered too.
    assert has_element?(
             view,
             ~s(select[name="settings[time_zone]"] option[value="Europe/Amsterdam"])
           )

    view
    |> form("#notification-settings-form", settings: %{quiet_from: "", quiet_until: ""})
    |> render_submit(%{settings: %{time_zone: "Mar/Teste"}})

    assert has_element?(view, "#notification-settings-form", "não é um fuso IANA conhecido")

    view
    |> form("#notification-settings-form",
      settings: %{
        alert_warning: "false",
        quiet_from: "22:00",
        quiet_until: "07:00",
        time_zone: "America/Sao_Paulo"
      }
    )
    |> render_submit()

    assert render(view) =~ "Preferências de notificação salvas."
    settings = Notifications.get_settings(Scope.for_user(owner))
    assert {settings.alert_warning, settings.quiet_until} == {false, ~T[07:00:00]}
    refute settings.trip_start_end

    view
    |> form("#notification-settings-form", settings: %{trip_start_end: "true"})
    |> render_submit()

    assert Notifications.get_settings(Scope.for_user(owner)).trip_start_end
  end

  # Readers hear when a trip starts and ends (#144), never alerts (#94).
  test "a reader links a channel and chooses trip start and end, with no alert choices", %{
    conn: conn,
    owner: owner
  } do
    {reader, _} = reader_fixture(owner)
    updates = FakeTelegram.start!()
    {:ok, view, _} = live(log_in(recycle(conn), reader), ~p"/account")

    assert has_element?(view, "#notifications")
    refute has_element?(view, ~s(input[name="settings[alert_critical]"]))
    refute has_element?(view, ~s(input[name="settings[alert_warning]"]))
    assert render(view) =~ "As mensagens esperam o horário de silêncio acabar."

    view |> element("#start-telegram") |> render_click()

    code =
      view |> element("#telegram-code") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

    FakeTelegram.message(updates, 100_200_300, "/start " <> code)
    view |> element("#check-telegram") |> render_click()
    assert has_element?(view, "#telegram-confirmed", "Vinculado")

    view
    |> form("#notification-settings-form", settings: %{trip_start_end: "true"})
    |> render_submit()

    assert render(view) =~ "Preferências de notificação salvas."
    assert Notifications.get_settings(Scope.for_user(reader)).trip_start_end
  end

  test "the alerts page logs each notification", %{conn: conn, owner: owner} do
    scope = Scope.for_user(owner)
    FakePushover.start!()
    {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
    assert_receive {:pushover, %{"message" => message}}
    {:ok, _} = Notifications.confirm(scope, hd(Regex.run(~r/\d{6}/, message)))

    {:ok, view, _} = live(conn, ~p"/alerts")
    assert has_element?(view, "#no-deliveries")

    rule = Repo.get_by!(Rule, key: "power_station_low")
    {:ok, _} = Alerts.update_rule(scope, rule, %{min_duration_s: 0})
    now = DateTime.utc_now()
    Alerts.evaluate(%Reading{source: "bluetti", data: %{"soc_pct" => 8}, ts: now}, %{}, now)

    [delivery] = Notifications.list_deliveries(scope)
    assert has_element?(view, ~s(#delivery-#{delivery.id}[data-status="queued"]), "Dono")
    assert has_element?(view, "#delivery-#{delivery.id} .hero-clock-mini")

    :ok = perform_job(Deliver, %{delivery_id: delivery.id})
    assert_receive {:pushover, %{"title" => "Bateria da estação de energia baixa"}}

    send(view.pid, :reage)
    assert has_element?(view, ~s(#delivery-#{delivery.id}[data-status="sent"]), "Enviada")
    assert has_element?(view, "#delivery-#{delivery.id} .hero-check-circle-mini")
  end

  test "the log shows each step of a critical alert's fallback, with its channel", %{
    conn: conn,
    owner: owner
  } do
    scope = Scope.for_user(owner)
    confirm_pushover(scope)
    link_telegram(scope)
    rule = Repo.get_by!(Rule, key: "power_station_low")
    {:ok, _} = Alerts.update_rule(scope, rule, %{min_duration_s: 0})
    now = DateTime.utc_now()
    Alerts.evaluate(%Reading{source: "bluetti", data: %{"soc_pct" => 5}, ts: now}, %{}, now)

    # Pushover refuses it: Telegram gets it at once.
    FakePushover.start!(fn _ -> {400, ~s({"errors":["user key is invalid"],"status":0})} end)
    [first] = Notifications.list_deliveries(scope)
    {:cancel, _} = perform_job(Deliver, %{delivery_id: first.id})
    [next, _first] = Notifications.list_deliveries(scope)
    :ok = perform_job(Deliver, %{delivery_id: next.id})

    {:ok, view, _} = live(conn, ~p"/alerts")

    assert has_element?(
             view,
             ~s(#delivery-#{first.id}[data-status="refused"]),
             "Recusada"
           )

    assert has_element?(view, "#delivery-#{first.id}", "Pushover")
    assert has_element?(view, "#delivery-#{first.id} .hero-x-circle-mini")
    assert has_element?(view, "#delivery-#{first.id}", "user key is invalid")
    assert has_element?(view, ~s(#delivery-#{next.id}[data-status="sent"]), "Telegram")

    assert has_element?(
             view,
             ~s(#delivery-#{next.id} [data-escalation="undelivered"]),
             "o canal anterior não a entregou"
           )

    # Not answered in time, as `Escalate` logs it.
    unanswered = Repo.update!(Ecto.Changeset.change(next, escalation: "unanswered"))
    send(view.pid, :reage)

    assert has_element?(
             view,
             ~s(#delivery-#{unanswered.id} [data-escalation="unanswered"]),
             "sem resposta a tempo"
           )
  end

  test "the log names the trip of a trip message", %{conn: conn, owner: owner} do
    scope = Scope.for_user(owner)
    FakePushover.start!()
    {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
    assert_receive {:pushover, %{"message" => message}}
    {:ok, _} = Notifications.confirm(scope, hd(Regex.run(~r/\d{6}/, message)))
    {:ok, _} = Notifications.update_settings(scope, %{"trip_start_end" => "true"})

    {:ok, trip} =
      Overlander.Trips.create_trip(scope, %{name: "Viagem teste", time_zone: "Etc/UTC"})

    {:ok, _} = Overlander.Trips.start_trip(scope, trip)

    {:ok, view, _} = live(conn, ~p"/alerts")
    [delivery] = Notifications.list_deliveries(scope)
    assert has_element?(view, "#delivery-#{delivery.id}", "Viagem teste · Viagem iniciada → Dono")
  end
end
