defmodule OverlanderWeb.NotificationsLiveTest do
  @moduledoc """
  Notification setup on /account, for the owner and readers (#25, #144), and
  the delivery log on /alerts.
  """
  # Not async: FakePushover changes the application's Pushover URL.
  use OverlanderWeb.ConnCase, async: false
  use Oban.Testing, repo: Overlander.Repo

  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Alerts.Rule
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

    view |> element("#remove-channel") |> render_click()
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
    previous = Application.fetch_env!(:overlander, :pushover)
    Application.put_env(:overlander, :pushover, Keyword.put(previous, :app_token, nil))
    on_exit(fn -> Application.put_env(:overlander, :pushover, previous) end)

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
    refute has_element?(view, "#channel-form")

    view |> element("#remove-telegram") |> render_click()
    assert render(view) =~ "Telegram removido."
    assert has_element?(view, "#start-telegram")
  end

  test "without a bot token Telegram is not offered", %{conn: conn} do
    previous = Application.fetch_env!(:overlander, :telegram)
    Application.put_env(:overlander, :telegram, Keyword.put(previous, :bot_token, nil))
    on_exit(fn -> Application.put_env(:overlander, :telegram, previous) end)

    {:ok, view, _} = live(conn, ~p"/account")
    assert has_element?(view, "#channel-form")
    refute has_element?(view, "#telegram")
  end

  test "sending a Pushover code drops a waiting Telegram code from the page", %{conn: conn} do
    FakeTelegram.start!()
    FakePushover.start!()
    {:ok, view, _} = live(conn, ~p"/account")

    view |> element("#start-telegram") |> render_click()
    assert has_element?(view, "#telegram-code")

    view |> form("#channel-form", channel: %{address: @key}) |> render_submit()
    refute has_element?(view, "#telegram-code")
    assert has_element?(view, "#start-telegram")
  end

  test "a linked Telegram stays removable after the bot token is unset", %{conn: conn} do
    updates = FakeTelegram.start!()
    {:ok, view, _} = live(conn, ~p"/account")
    view |> element("#start-telegram") |> render_click()

    code =
      view |> element("#telegram-code") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

    FakeTelegram.message(updates, 100_200_300, "/start " <> code)
    view |> element("#check-telegram") |> render_click()

    previous = Application.fetch_env!(:overlander, :telegram)
    Application.put_env(:overlander, :telegram, Keyword.put(previous, :bot_token, nil))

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

    view
    |> form("#notification-settings-form",
      settings: %{alert_warning: "false", quiet_from: "22:00", quiet_until: "07:00"}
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
