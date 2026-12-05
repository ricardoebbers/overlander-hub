defmodule Overlander.NotificationsTest do
  use Overlander.DataCase, async: true
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts
  alias Overlander.Accounts.Scope
  alias Overlander.Alerts
  alias Overlander.Alerts.{Alert, Rule}
  alias Overlander.Config
  alias Overlander.FakePushover
  alias Overlander.FakeTelegram
  alias Overlander.Notifications
  alias Overlander.Notifications.{Channel, Deliver, Delivery, Escalate, Settings}
  alias Overlander.Telemetry.Reading
  alias Overlander.Trips

  # A made-up Telegram chat id.
  @chat 100_200_300

  # Made up, in Pushover's format (30 letters and digits).
  @key "uTesteTesteTesteTesteTeste1234"
  @other_key "uOutraOutraOutraOutraOutra5678"

  setup do
    {owner, _} = owner_fixture("Pessoa Teste")
    %{owner: owner, scope: Scope.for_user(owner)}
  end

  defp code_from_pushover do
    assert_receive {:pushover, %{"message" => message}}
    [code] = Regex.run(~r/\d{6}/, message)
    code
  end

  defp confirmed_channel(scope, key \\ @key) do
    FakePushover.start!()
    {:ok, _} = Notifications.send_code(scope, %{"address" => key})
    {:ok, channel} = Notifications.confirm(scope, code_from_pushover())
    channel
  end

  defp alert(key, severity, value \\ 5.0) do
    rule = Repo.get_by!(Rule, key: key)
    now = DateTime.utc_now()

    %Alert{rule_id: rule.id, severity: severity, value: value}
    |> Ecto.Changeset.change(raised_at: now, last_raised_at: now)
    |> Repo.insert!()
    |> Repo.preload(:rule)
  end

  defp deliveries, do: Repo.all(from d in Delivery, order_by: d.id)

  # Runs `fun` in two processes at once, each held after its first query on
  # the channels until both got there: two taps on /account (two tabs, or a
  # slow socket) at once (#190). Code that reads the channel before writing it
  # has both taps read that there is none yet, then both insert.
  defp twice_at_once(fun) do
    test = self()
    id = {__MODULE__, make_ref()}
    :ok = :telemetry.attach(id, [:overlander, :repo, :query], &__MODULE__.hold_tap/4, test)
    on_exit(fn -> :telemetry.detach(id) end)

    taps =
      for _ <- 1..2 do
        Task.async(fn ->
          Process.put(:tap, test)
          fun.()
        end)
      end

    held =
      for _ <- taps do
        assert_receive {:held, pid}, 2_000
        pid
      end

    Enum.each(held, &send(&1, :go))
    Task.await_many(taps)
  end

  @doc false
  def hold_tap(_event, _measurements, %{source: "notification_channels"}, test) do
    if Process.delete(:tap) == test do
      send(test, {:held, self()})
      receive do: (:go -> :ok)
    end
  end

  def hold_tap(_event, _measurements, _metadata, _test), do: :ok

  describe "channel confirmation" do
    test "sends a code to the key and confirms it with that code", %{scope: scope} do
      FakePushover.start!()

      assert {:ok, %Channel{confirmed_at: nil}} =
               Notifications.send_code(scope, %{"address" => " #{@key} "})

      assert_receive {:pushover, fields}
      assert fields["token"] == "test-app-token"
      assert fields["user"] == @key
      # The owner's language is the default, Brazilian Portuguese.
      assert fields["message"] =~ ~r/^Seu código de confirmação: \d{6}$/
      [code] = Regex.run(~r/\d{6}/, fields["message"])

      wrong = if code == "000000", do: "111111", else: "000000"
      assert Notifications.confirm(scope, wrong) == {:error, :wrong_code}
      assert {:ok, %Channel{confirmed_at: %DateTime{}}} = Notifications.confirm(scope, code)
      # Used up.
      assert Notifications.confirm(scope, code) == {:error, :expired}
      refute Repo.reload!(Notifications.get_channel(scope, "pushover")).code_hash
    end

    test "refuses a key that is not 30 letters and digits, without sending", %{scope: scope} do
      FakePushover.start!()

      for bad <- ["", "short", String.duplicate("a", 31), "uTesteTesteTesteTesteTeste12-4"] do
        assert {:error, %Ecto.Changeset{} = cs} =
                 Notifications.send_code(scope, %{"address" => bad})

        assert errors_on(cs)[:address]
      end

      refute_received {:pushover, _}
      assert Notifications.get_channel(scope, "pushover") == nil
    end

    test "a key Pushover refuses is not saved", %{scope: scope} do
      FakePushover.start!(fn _ ->
        {400, ~s({"user":"invalid","errors":["user key is invalid"],"status":0})}
      end)

      assert Notifications.send_code(scope, %{"address" => @key}) ==
               {:error, {:rejected, "user key is invalid"}}

      assert Notifications.get_channel(scope, "pushover") == nil
    end

    test "nothing is sent while the server has no Pushover token", %{scope: scope} do
      Config.put(:pushover, Keyword.put(Config.fetch!(:pushover), :app_token, nil))

      assert Notifications.send_code(scope, %{"address" => @key}) == {:error, :not_configured}
    end

    test "a code stops working after 5 tries or 15 minutes", %{scope: scope} do
      FakePushover.start!()
      {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
      code = code_from_pushover()
      wrong = if code == "000000", do: "111111", else: "000000"

      for _ <- 1..5, do: assert(Notifications.confirm(scope, wrong) == {:error, :wrong_code})
      assert Notifications.confirm(scope, code) == {:error, :expired}

      {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
      code = code_from_pushover()

      Repo.update_all(Channel,
        set: [code_sent_at: DateTime.add(DateTime.utc_now(:second), -16 * 60)]
      )

      assert Notifications.confirm(scope, code) == {:error, :expired}
    end

    test "a key replaced while its code is checked stays unconfirmed", %{scope: scope} do
      FakePushover.start!()
      {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
      code = code_from_pushover()

      # The check is held after it read the row; "Send code" for another key
      # (another tab, #196) lands before it writes.
      test = self()
      id = {__MODULE__, make_ref()}
      :ok = :telemetry.attach(id, [:overlander, :repo, :query], &__MODULE__.hold_tap/4, test)
      on_exit(fn -> :telemetry.detach(id) end)

      check =
        Task.async(fn ->
          Process.put(:tap, test)
          Notifications.confirm(scope, code)
        end)

      assert_receive {:held, pid}, 2_000
      {:ok, _} = Notifications.send_code(scope, %{"address" => @other_key})
      send(pid, :go)

      assert Task.await(check) == {:error, :expired}
      channel = Notifications.get_channel(scope, "pushover")
      assert channel.address == @other_key
      assert channel.confirmed_at == nil
      # The code sent to the new key still confirms it.
      assert {:ok, %Channel{confirmed_at: %DateTime{}}} =
               Notifications.confirm(scope, code_from_pushover())
    end

    test "a new key replaces the old one, unconfirmed", %{scope: scope} do
      %Channel{id: id} = confirmed_channel(scope)
      {:ok, channel} = Notifications.send_code(scope, %{"address" => @other_key})
      assert channel.id == id
      assert channel.address == @other_key
      assert channel.confirmed_at == nil
      assert Repo.aggregate(Channel, :count) == 1
    end

    test "two taps at once keep one key, and one of the two codes confirms it", %{
      scope: scope
    } do
      FakePushover.start!()

      assert [{:ok, %Channel{id: id}}, {:ok, %Channel{id: id}}] =
               twice_at_once(fn -> Notifications.send_code(scope, %{"address" => @key}) end)

      assert Repo.aggregate(Channel, :count) == 1
      codes = [code_from_pushover(), code_from_pushover()]
      confirmed = Enum.filter(codes, &match?({:ok, _}, Notifications.confirm(scope, &1)))
      assert length(confirmed) == 1
    end

    test "a code replaced by a later send is told apart from a wrong one, and spends no try",
         %{scope: scope} do
      FakePushover.start!()

      # Two tabs (#195): either push may reach the phone last.
      [{:ok, _}, {:ok, _}] =
        twice_at_once(fn -> Notifications.send_code(scope, %{"address" => @key}) end)

      codes = [code_from_pushover(), code_from_pushover()]
      %Channel{code_hash: stored} = Notifications.get_channel(scope, "pushover")
      {[code], [replaced]} = Enum.split_with(codes, &(:crypto.hash(:sha256, &1) == stored))

      for _ <- 1..6, do: assert(Notifications.confirm(scope, replaced) == {:error, :replaced})
      assert Notifications.get_channel(scope, "pushover").code_attempts == 0
      wrong = Enum.find(["000000", "111111", "222222"], &(&1 not in codes))
      assert Notifications.confirm(scope, wrong) == {:error, :wrong_code}

      assert {:ok, %Channel{confirmed_at: %DateTime{}, replaced_code_hashes: []}} =
               Notifications.confirm(scope, code)

      assert Notifications.confirm(scope, replaced) == {:error, :expired}
    end

    test "every older code of the window is told replaced, and spends no try", %{scope: scope} do
      FakePushover.start!()

      # Three tabs, or "Send code" tapped again while the pushes are slow (#206).
      [oldest, older, code] =
        for _ <- 1..3 do
          {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
          code_from_pushover()
        end

      for replaced <- [oldest, older, oldest] do
        assert Notifications.confirm(scope, replaced) == {:error, :replaced}
      end

      assert Notifications.get_channel(scope, "pushover").code_attempts == 0
      assert {:ok, %Channel{confirmed_at: %DateTime{}}} = Notifications.confirm(scope, code)
      assert Notifications.confirm(scope, oldest) == {:error, :expired}
    end

    test "only the last 5 replaced codes are kept, and the 5 tries still bound guesses", %{
      scope: scope
    } do
      FakePushover.start!()

      codes =
        for _ <- 1..7 do
          {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
          code_from_pushover()
        end

      [dropped | later] = codes
      {kept, [code]} = Enum.split(later, 5)
      hashes = kept |> Enum.reverse() |> Enum.map(&:crypto.hash(:sha256, &1))
      assert Notifications.get_channel(scope, "pushover").replaced_code_hashes == hashes

      assert Notifications.confirm(scope, dropped) == {:error, :wrong_code}

      for replaced <- kept,
          do: assert(Notifications.confirm(scope, replaced) == {:error, :replaced})

      wrong = Enum.find(["000000", "111111", "222222", "333333"], &(&1 not in codes))
      for _ <- 1..4, do: assert(Notifications.confirm(scope, wrong) == {:error, :wrong_code})

      for typed <- [code | kept],
          do: assert(Notifications.confirm(scope, typed) == {:error, :expired})
    end

    test "a replaced code gets no try past the limit, nor confirms another key", %{scope: scope} do
      FakePushover.start!()
      {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
      replaced = code_from_pushover()
      {:ok, _} = Notifications.send_code(scope, %{"address" => @other_key})
      code = code_from_pushover()
      assert Notifications.confirm(scope, replaced) == {:error, :replaced}

      wrong = Enum.find(["000000", "111111", "222222"], &(&1 not in [code, replaced]))
      for _ <- 1..5, do: assert(Notifications.confirm(scope, wrong) == {:error, :wrong_code})
      assert Notifications.confirm(scope, replaced) == {:error, :expired}
      assert Notifications.confirm(scope, code) == {:error, :expired}
      assert Notifications.get_channel(scope, "pushover").confirmed_at == nil
    end

    test "clearing a saved key is a form error, not a crash", %{scope: scope} do
      confirmed_channel(scope)

      assert {:error, cs} = Notifications.send_code(scope, %{"address" => " "})
      assert errors_on(cs).address == ["can't be blank"]
      refute_received {:pushover, _}
      assert Notifications.get_channel(scope, "pushover").confirmed_at
    end

    test "each person sees and removes only their own channel", %{scope: scope, owner: owner} do
      confirmed_channel(scope)
      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)

      assert Notifications.get_channel(rscope, "pushover") == nil
      assert Notifications.confirm(rscope, "123456") == {:error, :expired}
      :ok = Notifications.delete_channel(rscope, "pushover")
      assert Notifications.get_channel(scope, "pushover")

      :ok = Notifications.delete_channel(scope, "pushover")
      assert Notifications.get_channel(scope, "pushover") == nil
    end
  end

  describe "Telegram link" do
    setup do
      %{updates: FakeTelegram.start!()}
    end

    defp linked_telegram(scope, updates) do
      {:ok, %{code: code}} = Notifications.start_telegram(scope)
      FakeTelegram.message(updates, @chat, "/start " <> code)
      {:ok, channel} = Notifications.check_telegram(scope, code)
      channel
    end

    test "links the private chat that sends the bot the code", %{scope: scope, updates: updates} do
      assert {:ok, %{code: code, bot: "TesteOverlanderBot"}} = Notifications.start_telegram(scope)
      assert code =~ ~r/\A[A-Za-z0-9_-]{22}\z/

      assert %Channel{kind: "telegram", address: nil, confirmed_at: nil} =
               channel = Notifications.get_channel(scope, "telegram")

      refute channel.code_hash == code
      assert Notifications.check_telegram(scope, code) == {:error, :waiting}

      # The t.me link sends "/start CODE"; the code typed on its own works too.
      FakeTelegram.message(updates, @chat, "  #{code}\n")

      assert {:ok, %Channel{kind: "telegram", address: "100200300", code_hash: nil} = linked} =
               Notifications.check_telegram(scope, code)

      assert linked.confirmed_at
      # What was read is confirmed to Telegram (offset past the last update).
      assert_received {:telegram, "getUpdates", %{"offset" => "2"}}
    end

    test "skips groups, other codes and updates of another shape", %{
      scope: scope,
      updates: updates
    } do
      {:ok, %{code: code}} = Notifications.start_telegram(scope)
      FakeTelegram.message(updates, @chat, "/start " <> code, "group")
      FakeTelegram.message(updates, @chat, "/start " <> String.duplicate("A", 22))
      FakeTelegram.message(updates, @chat, "/start " <> code <> " extra")

      assert Notifications.check_telegram(scope, code) == {:error, :waiting}

      FakeTelegram.start!(fn
        "getUpdates", %{"offset" => "0"} ->
          {200,
           ~s({"ok":true,"result":[{"update_id":"x"},{"update_id":7,"message":{"chat":{"id":"1","type":"private"},"text":"#{code}"}},{"update_id":8,"message":{"chat":{"id":1,"type":"private"},"text":5}},"junk"]})}

        _method, _fields ->
          nil
      end)

      assert Notifications.check_telegram(scope, code) == {:error, :waiting}
      assert_received {:telegram, "getUpdates", %{"offset" => "9"}}

      FakeTelegram.start!(fn _method, _fields -> {200, ~s({"ok":true,"result":{"a":1}})} end)
      assert Notifications.check_telegram(scope, code) == {:error, :unavailable}
      assert Notifications.get_channel(scope, "telegram").confirmed_at == nil
    end

    test "a code works for 15 minutes", %{scope: scope, updates: updates} do
      {:ok, %{code: code}} = Notifications.start_telegram(scope)

      Repo.update_all(Channel,
        set: [code_sent_at: DateTime.add(DateTime.utc_now(:second), -16 * 60)]
      )

      FakeTelegram.message(updates, @chat, code)
      assert Notifications.check_telegram(scope, code) == {:error, :expired}
      assert Notifications.get_channel(scope, "telegram").confirmed_at == nil
    end

    test "links every waiting code it reads, not only the asker's", %{
      scope: scope,
      owner: owner,
      updates: updates
    } do
      {reader, _} = reader_fixture(owner)
      reader_scope = Scope.for_user(reader)
      {:ok, %{code: reader_code}} = Notifications.start_telegram(reader_scope)
      {:ok, %{code: code}} = Notifications.start_telegram(scope)
      FakeTelegram.message(updates, 555, "/start " <> reader_code)

      assert Notifications.check_telegram(scope, code) == {:error, :waiting}

      assert %Channel{address: "555", confirmed_at: %DateTime{}} =
               Notifications.get_channel(reader_scope, "telegram")
    end

    test "sits next to Pushover, and the Pushover code form cannot confirm it", %{
      scope: scope,
      updates: updates
    } do
      pushover = confirmed_channel(scope)
      {:ok, %{code: code}} = Notifications.start_telegram(scope)

      assert %Channel{kind: "telegram", confirmed_at: nil} =
               Notifications.get_channel(scope, "telegram")

      assert Notifications.confirm(scope, code) == {:error, :expired}
      assert Notifications.get_channel(scope, "telegram").confirmed_at == nil
      assert Notifications.get_channel(scope, "pushover").confirmed_at

      # Linked second, so second in the order until the person moves it up.
      FakeTelegram.message(updates, @chat, code)
      {:ok, telegram} = Notifications.check_telegram(scope, code)
      assert Enum.map(Notifications.list_channels(scope), & &1.id) == [pushover.id, telegram.id]

      :ok = Notifications.put_channel_first(scope, "telegram")
      assert Enum.map(Notifications.list_channels(scope), & &1.id) == [telegram.id, pushover.id]
      :ok = Notifications.put_channel_first(scope, "pushover")
      assert Enum.map(Notifications.list_channels(scope), & &1.id) == [pushover.id, telegram.id]

      # Removing one keeps the other.
      :ok = Notifications.delete_channel(scope, "telegram")
      assert Enum.map(Notifications.list_channels(scope), & &1.id) == [pushover.id]
    end

    test "two taps at once show two codes; the one stored links", %{
      scope: scope,
      updates: updates
    } do
      assert [{:ok, %{code: a}}, {:ok, %{code: b}}] =
               twice_at_once(fn -> Notifications.start_telegram(scope) end)

      assert Repo.aggregate(Channel, :count) == 1
      %Channel{code_hash: stored} = Notifications.get_channel(scope, "telegram")
      [code] = Enum.filter([a, b], &(:crypto.hash(:sha256, &1) == stored))

      FakeTelegram.message(updates, @chat, code)

      assert {:ok, %Channel{confirmed_at: %DateTime{}}} =
               Notifications.check_telegram(scope, code)
    end

    test "a code replaced from another tab is told so; the stored one links", %{
      scope: scope,
      updates: updates
    } do
      [{:ok, %{code: a}}, {:ok, %{code: b}}] =
        twice_at_once(fn -> Notifications.start_telegram(scope) end)

      # The page holds its code: the server keeps no hash of the one replaced.
      %Channel{code_hash: stored, replaced_code_hashes: []} =
        Notifications.get_channel(scope, "telegram")

      {[code], [replaced]} = Enum.split_with([a, b], &(:crypto.hash(:sha256, &1) == stored))

      assert Notifications.check_telegram(scope, replaced) == {:error, :replaced}
      assert Notifications.check_telegram(scope, code) == {:error, :waiting}
      # Sent to the bot, the replaced code links nothing.
      FakeTelegram.message(updates, @chat, replaced)
      assert Notifications.check_telegram(scope, replaced) == {:error, :replaced}
      assert Notifications.get_channel(scope, "telegram").confirmed_at == nil

      # Once the other tab's code is sent, both pages see the chat linked.
      FakeTelegram.message(updates, @chat, code)

      assert {:ok, %Channel{confirmed_at: %DateTime{}}} =
               Notifications.check_telegram(scope, replaced)
    end

    test "a refused or missing bot token starts nothing", %{scope: scope} do
      FakeTelegram.start!(fn "getMe", _ ->
        {401, ~s({"ok":false,"error_code":401,"description":"Unauthorized"})}
      end)

      assert Notifications.start_telegram(scope) == {:error, {:rejected, "Unauthorized"}}

      Config.put(:telegram, Keyword.put(Config.fetch!(:telegram), :bot_token, nil))

      assert Notifications.start_telegram(scope) == {:error, :not_configured}

      assert Notifications.check_telegram(scope, String.duplicate("A", 22)) ==
               {:error, :not_configured}

      assert Notifications.get_channel(scope, "telegram") == nil
    end

    test "a linked chat gets the alerts, logged like Pushover's", %{
      scope: scope,
      updates: updates
    } do
      linked_telegram(scope, updates)
      :ok = Notifications.alert_raised(alert("power_station_low", "critical"))
      [delivery] = deliveries()

      assert :ok = perform_job(Deliver, %{delivery_id: delivery.id})

      assert_received {:telegram, "sendMessage",
                       %{
                         "chat_id" => "100200300",
                         "text" => "Bateria da estação de energia baixa\nCrítico: 5 %"
                       } = fields}

      refute Map.has_key?(fields, "parse_mode")
      assert %Delivery{status: "sent", error: nil} = Repo.reload!(delivery)
    end

    test "a bot the person blocked is not retried; an outage is", %{
      scope: scope,
      updates: updates
    } do
      linked_telegram(scope, updates)
      :ok = Notifications.alert_raised(alert("fuel_low", "critical"))
      [delivery] = deliveries()

      FakeTelegram.start!(fn "sendMessage", _ -> {500, "down"} end)

      assert {:error, :unavailable} =
               perform_job(Deliver, %{delivery_id: delivery.id}, attempt: 1)

      assert %Delivery{status: "queued", error: "Telegram unreachable"} = Repo.reload!(delivery)

      FakeTelegram.start!(fn "sendMessage", _ ->
        {403,
         ~s({"ok":false,"error_code":403,"description":"Forbidden: bot was blocked by the user"})}
      end)

      assert {:cancel, "Forbidden: bot was blocked by the user"} =
               perform_job(Deliver, %{delivery_id: delivery.id}, attempt: 2)

      assert %Delivery{status: "refused"} = Repo.reload!(delivery)
    end
  end

  describe "preferences" do
    test "default to every alert and no quiet hours", %{scope: scope} do
      assert %Settings{alert_critical: true, alert_warning: true, quiet_from: nil} =
               Notifications.get_settings(scope)
    end

    test "are saved per person and validated", %{scope: scope, owner: owner} do
      assert {:ok, %Settings{}} =
               Notifications.update_settings(scope, %{
                 "alert_warning" => "false",
                 "quiet_from" => "22:00",
                 "quiet_until" => "07:00",
                 "time_zone" => "Etc/UTC"
               })

      assert %Settings{alert_warning: false, quiet_from: ~T[22:00:00]} =
               Notifications.get_settings(scope)

      {reader, _} = reader_fixture(owner)
      assert Notifications.get_settings(Scope.for_user(reader)).alert_warning

      assert {:error, cs} = Notifications.update_settings(scope, %{"time_zone" => "Mars/Base"})
      assert errors_on(cs).time_zone == ["is not a known IANA time zone"]

      for {from, until} <- [{"22:00", ""}, {"", "07:00"}, {"07:00", "07:00"}] do
        assert {:error, cs} =
                 Notifications.update_settings(scope, %{
                   "quiet_from" => from,
                   "quiet_until" => until
                 })

        assert errors_on(cs).quiet_until == ["give both times, and different ones"]
      end
    end

    test "quiet hours end at the next quiet_until, over midnight too" do
      night = %Settings{quiet_from: ~T[22:00:00], quiet_until: ~T[07:00:00], time_zone: "Etc/UTC"}
      day = %Settings{quiet_from: ~T[13:00:00], quiet_until: ~T[15:00:00], time_zone: "Etc/UTC"}

      assert Settings.quiet_until(night, ~U[2026-03-10 23:30:00Z]) == ~U[2026-03-11 07:00:00Z]
      assert Settings.quiet_until(night, ~U[2026-03-10 22:00:00Z]) == ~U[2026-03-11 07:00:00Z]
      assert Settings.quiet_until(night, ~U[2026-03-11 03:00:00Z]) == ~U[2026-03-11 07:00:00Z]
      assert Settings.quiet_until(night, ~U[2026-03-11 07:00:00Z]) == nil
      assert Settings.quiet_until(night, ~U[2026-03-11 12:00:00Z]) == nil
      assert Settings.quiet_until(day, ~U[2026-03-11 14:00:00Z]) == ~U[2026-03-11 15:00:00Z]
      assert Settings.quiet_until(day, ~U[2026-03-11 12:59:59Z]) == nil
      assert Settings.quiet_until(day, ~U[2026-03-11 16:00:00Z]) == nil
      assert Settings.quiet_until(%Settings{}, ~U[2026-03-11 03:00:00Z]) == nil

      # Local time: 22:00-07:00 in São Paulo (UTC-3) is 01:00-10:00 UTC.
      sp = %{night | time_zone: "America/Sao_Paulo"}
      assert Settings.quiet_until(sp, ~U[2026-03-11 02:00:00Z]) == ~U[2026-03-11 10:00:00Z]
      assert Settings.quiet_until(sp, ~U[2026-03-11 00:30:00Z]) == nil
    end
  end

  describe "alert_raised/2" do
    test "queues one delivery per owner with a confirmed channel", %{scope: scope} do
      channel = confirmed_channel(scope)
      alert = alert("power_station_low", "critical")

      :ok = Notifications.alert_raised(alert)

      assert [%Delivery{status: "queued", severity: "critical"} = delivery] = deliveries()
      assert delivery.channel_id == channel.id
      assert_enqueued(worker: Deliver, args: %{delivery_id: delivery.id}, queue: :notifications)
    end

    test "skips people without a confirmed channel, and readers", %{scope: scope, owner: owner} do
      FakePushover.start!()
      {:ok, _} = Notifications.send_code(scope, %{"address" => @key})
      assert_receive {:pushover, _owner_code}
      {reader, _} = reader_fixture(owner, "esposa", "Pessoa Leitora")
      confirmed_channel(Scope.for_user(reader), @other_key)

      :ok = Notifications.alert_raised(alert("power_station_low", "critical"))

      assert deliveries() == []
      refute_enqueued(worker: Deliver)
    end

    # Alerts are about the car and the hub: owner only, whatever the profile (#94).
    test "a reader never gets an alert, even with the widest profile", %{
      scope: scope,
      owner: owner
    } do
      {reader, _} = reader_fixture(owner, "custom", "Pessoa Leitora")

      {:ok, reader} =
        Accounts.update_profile(scope, reader, %{
          can_live_video: true,
          can_album: true,
          can_chat: true
        })

      # The reader's defaults want every alert.
      confirmed_channel(Scope.for_user(reader), @other_key)
      confirmed_channel(scope)

      # Each rule's alert, raised as a warning and then again as critical.
      for %Rule{key: key} <- Repo.all(Rule) do
        warning = alert(key, "warning")
        :ok = Notifications.alert_raised(warning)
        critical = warning |> Ecto.Changeset.change(severity: "critical") |> Repo.update!()
        :ok = Notifications.alert_raised(critical)
      end

      assert [_ | _] = sent = deliveries()
      assert length(sent) == 2 * Repo.aggregate(Rule, :count)
      assert Enum.all?(sent, &(&1.user_id == owner.id))
    end

    test "follows the person's choice of alerts", %{scope: scope} do
      confirmed_channel(scope)
      {:ok, _} = Notifications.update_settings(scope, %{"alert_warning" => "false"})

      :ok = Notifications.alert_raised(alert("power_station_low", "warning", 15.0))
      assert deliveries() == []

      :ok = Notifications.alert_raised(alert("fuel_low", "critical"))
      assert [%Delivery{severity: "critical"}] = deliveries()
    end

    test "holds warnings until quiet hours end; critical alerts go at once", %{scope: scope} do
      confirmed_channel(scope)

      {:ok, _} =
        Notifications.update_settings(scope, %{
          "quiet_from" => "22:00",
          "quiet_until" => "07:00",
          "time_zone" => "Etc/UTC"
        })

      night = ~U[2026-03-10 23:30:00Z]
      :ok = Notifications.alert_raised(alert("power_station_low", "warning", 15.0), night)
      :ok = Notifications.alert_raised(alert("fuel_low", "critical"), night)

      [warning, critical] = deliveries()

      assert_enqueued(
        worker: Deliver,
        args: %{delivery_id: warning.id},
        scheduled_at: ~U[2026-03-11 07:00:00Z]
      )

      [job] = all_enqueued(worker: Deliver, args: %{delivery_id: critical.id})
      assert DateTime.diff(job.scheduled_at, DateTime.utc_now()) <= 1
    end

    test "is called when the alert engine raises an alert", %{scope: scope} do
      confirmed_channel(scope)
      # The power station rule needs 120 s below its threshold.
      t0 = DateTime.utc_now()
      t1 = DateTime.add(t0, 120)

      streaks =
        Alerts.evaluate(%Reading{source: "bluetti", data: %{"soc_pct" => 5}, ts: t0}, %{}, t0)

      Alerts.evaluate(%Reading{source: "bluetti", data: %{"soc_pct" => 5}, ts: t1}, streaks, t1)

      assert [%Delivery{severity: "critical"} = delivery] = deliveries()
      assert_enqueued(worker: Deliver, args: %{delivery_id: delivery.id})
    end
  end

  describe "Deliver" do
    setup %{scope: scope} do
      channel = confirmed_channel(scope)
      %{channel: channel}
    end

    defp queued(severity \\ "critical", key \\ "power_station_low") do
      :ok = Notifications.alert_raised(alert(key, severity, 5.0))
      deliveries() |> List.last()
    end

    test "sends the alert in the person's language and logs it" do
      delivery = queued()

      assert :ok = perform_job(Deliver, %{delivery_id: delivery.id})

      assert_receive {:pushover, fields}
      assert fields["user"] == @key
      assert fields["title"] == "Bateria da estação de energia baixa"
      assert fields["message"] == "Crítico: 5 %"
      assert fields["priority"] == "1"
      assert fields["timestamp"]

      assert %Delivery{status: "sent", sent_at: %DateTime{}, error: nil} = Repo.reload!(delivery)
    end

    test "warnings go with normal priority", %{scope: scope, owner: owner} do
      {:ok, _} = Overlander.Accounts.update_locale(scope, owner, %{"locale" => "en"})
      delivery = queued("warning", "fuel_low")

      assert :ok = perform_job(Deliver, %{delivery_id: delivery.id})

      assert_receive {:pushover,
                      %{"priority" => "0", "title" => "Fuel low", "message" => "Warning: 5 %"}}
    end

    test "is cancelled when the alert was answered first", %{scope: scope} do
      delivery = queued()
      {:ok, _} = Alerts.acknowledge(scope, delivery.alert_id)

      assert :ok = perform_job(Deliver, %{delivery_id: delivery.id})
      refute_received {:pushover, _}
      assert Repo.reload!(delivery).status == "cancelled"
    end

    test "is cancelled when the channel was removed or the alert raised again", %{scope: scope} do
      first = queued()
      :ok = Notifications.alert_raised(Repo.preload(Repo.get!(Alert, first.alert_id), :rule))

      assert :ok = perform_job(Deliver, %{delivery_id: first.id})
      assert Repo.reload!(first).status == "cancelled"

      second = List.last(deliveries())
      :ok = Notifications.delete_channel(scope, "pushover")
      assert :ok = perform_job(Deliver, %{delivery_id: second.id})
      assert Repo.reload!(second).status == "cancelled"
      refute_received {:pushover, _}
    end

    test "retries while Pushover is down and gives up after the last attempt" do
      FakePushover.start!(fn _ -> {500, "down"} end)
      delivery = queued()

      assert {:error, :unavailable} =
               perform_job(Deliver, %{delivery_id: delivery.id}, attempt: 1)

      assert %Delivery{status: "queued", error: "Pushover unreachable"} = Repo.reload!(delivery)

      assert {:error, :unavailable} =
               perform_job(Deliver, %{delivery_id: delivery.id}, attempt: 10)

      assert %Delivery{status: "failed"} = Repo.reload!(delivery)
    end

    test "does not repeat a request Pushover refused" do
      FakePushover.start!(fn _ -> {400, ~s({"errors":["user key is invalid"],"status":0})} end)
      delivery = queued()

      assert {:cancel, "user key is invalid"} = perform_job(Deliver, %{delivery_id: delivery.id})
      assert %Delivery{status: "refused", error: "user key is invalid"} = Repo.reload!(delivery)
    end

    test "the log is the owner's", %{scope: scope, owner: owner} do
      delivery = queued()

      assert [%Delivery{id: id, user: %{name: "Pessoa Teste"}}] =
               Notifications.list_deliveries(scope)

      assert id == delivery.id

      {reader, _} = reader_fixture(owner)
      assert Notifications.list_deliveries(Scope.for_user(reader)) == []
    end
  end

  # #88: a critical alert falls back to the person's next channel.
  describe "fallback to the next channel" do
    setup %{scope: scope} do
      updates = FakeTelegram.start!()
      pushover = confirmed_channel(scope)
      telegram = linked_telegram(scope, updates)
      %{pushover: pushover, telegram: telegram}
    end

    defp raised(severity \\ "critical", key \\ "power_station_low") do
      alert = alert(key, severity)
      :ok = Notifications.alert_raised(alert)
      {alert, List.last(deliveries())}
    end

    defp refusing_pushover,
      do:
        FakePushover.start!(fn _ -> {400, ~s({"errors":["user key is invalid"],"status":0})} end)

    test "a critical alert goes to the first channel only, with a look for an answer later",
         %{pushover: pushover} do
      {_alert, delivery} = raised()

      assert [%Delivery{escalation: nil} = ^delivery] = deliveries()
      assert delivery.channel_id == pushover.id
      [job] = all_enqueued(worker: Escalate, args: %{delivery_id: delivery.id})
      assert_in_delta DateTime.diff(job.scheduled_at, DateTime.utc_now()), 10 * 60, 2
    end

    test "a shorter escalation minute, as the browser journeys set it, brings the look closer" do
      Config.put(:escalation_minute_ms, 2_000)
      {_alert, delivery} = raised()

      [job] = all_enqueued(worker: Escalate, args: %{delivery_id: delivery.id})
      assert_in_delta DateTime.diff(job.scheduled_at, DateTime.utc_now()), 10 * 2, 2
    end

    test "warnings and trip messages go to the first channel only, with no fallback", %{
      scope: scope,
      telegram: telegram
    } do
      :ok = Notifications.put_channel_first(scope, "telegram")
      {:ok, _} = Notifications.update_settings(scope, %{"trip_start_end" => "true"})
      {_alert, warning} = raised("warning")
      {:ok, _} = Trips.start_trip(scope, trip_fixture(scope))

      assert [%{kind: "alert"}, %{kind: "trip_started"}] = deliveries()
      assert Enum.all?(deliveries(), &(&1.channel_id == telegram.id))
      refute_enqueued(worker: Escalate)

      refusing_pushover()

      FakeTelegram.start!(fn "sendMessage", _ ->
        {403, ~s({"ok":false,"description":"blocked"})}
      end)

      assert {:cancel, _} = perform_job(Deliver, %{delivery_id: warning.id})
      assert length(deliveries()) == 2
    end

    test "a refused critical alert goes to the next channel at once", %{telegram: telegram} do
      refusing_pushover()
      {_alert, first} = raised()

      assert {:cancel, "user key is invalid"} = perform_job(Deliver, %{delivery_id: first.id})
      assert %Delivery{status: "refused"} = Repo.reload!(first)

      [_, next] = deliveries()

      assert %Delivery{escalation: "undelivered", severity: "critical", status: "queued"} = next
      assert next.channel_id == telegram.id
      assert next.alert_id == first.alert_id
      [job] = all_enqueued(worker: Deliver, args: %{delivery_id: next.id})
      assert DateTime.diff(job.scheduled_at, DateTime.utc_now()) <= 1

      assert :ok = perform_job(Deliver, %{delivery_id: next.id})
      assert_received {:telegram, "sendMessage", %{"chat_id" => "100200300"}}
      assert %Delivery{status: "sent"} = Repo.reload!(next)
    end

    test "a critical alert goes on when the retries give up, not before" do
      FakePushover.start!(fn _ -> {500, "down"} end)
      {_alert, first} = raised()

      assert {:error, :unavailable} = perform_job(Deliver, %{delivery_id: first.id}, attempt: 9)
      assert [_] = deliveries()

      assert {:error, :unavailable} = perform_job(Deliver, %{delivery_id: first.id}, attempt: 10)
      assert [%Delivery{status: "failed"}, %Delivery{escalation: "undelivered"}] = deliveries()
    end

    test "an unanswered critical alert goes on after the owner's time", %{
      scope: scope,
      telegram: telegram
    } do
      {:ok, _} = Notifications.update_settings(scope, %{"escalate_after_min" => "3"})
      {_alert, first} = raised()
      :ok = perform_job(Deliver, %{delivery_id: first.id})

      [job] = all_enqueued(worker: Escalate, args: %{delivery_id: first.id})
      assert_in_delta DateTime.diff(job.scheduled_at, DateTime.utc_now()), 3 * 60, 2

      assert :ok = perform_job(Escalate, %{delivery_id: first.id})
      [_, next] = deliveries()
      assert %Delivery{escalation: "unanswered", channel_id: channel_id} = next
      assert channel_id == telegram.id
      assert_enqueued(worker: Deliver, args: %{delivery_id: next.id})
    end

    test "0 minutes never sends an unanswered alert on; a refused one still goes", %{
      scope: scope
    } do
      {:ok, _} = Notifications.update_settings(scope, %{"escalate_after_min" => "0"})
      refusing_pushover()
      {_alert, first} = raised()

      refute_enqueued(worker: Escalate)
      {:cancel, _} = perform_job(Deliver, %{delivery_id: first.id})
      assert [_, %Delivery{escalation: "undelivered"}] = deliveries()
    end

    test "an answered, resolved or no longer critical alert does not go on", %{scope: scope} do
      {alert, first} = raised()
      {:ok, _} = Alerts.acknowledge(scope, alert.id)
      assert :ok = perform_job(Escalate, %{delivery_id: first.id})

      {alert, first} = raised("critical", "fuel_low")
      {:ok, _} = Alerts.resolve(scope, alert.id)
      assert :ok = perform_job(Escalate, %{delivery_id: first.id})

      {alert, first} = raised("critical", "car_battery_low")
      alert |> Ecto.Changeset.change(severity: "warning") |> Repo.update!()
      assert :ok = perform_job(Escalate, %{delivery_id: first.id})

      assert Enum.all?(deliveries(), &(&1.escalation == nil))
    end

    test "a raise goes on to each channel once, however it got there; the next raise again" do
      refusing_pushover()
      {alert, first} = raised()
      {:cancel, _} = perform_job(Deliver, %{delivery_id: first.id})

      # The look for an answer finds Telegram already reached; so does a second refusal.
      assert :ok = perform_job(Escalate, %{delivery_id: first.id})
      assert :ok = Notifications.escalate(first.id, :undelivered)
      assert [nil, "undelivered"] = Enum.map(deliveries(), & &1.escalation)

      # Raised again (worse, or 30 minutes on) and refused again: Telegram hears it again.
      :ok = Notifications.alert_raised(alert)
      again = List.last(deliveries())
      {:cancel, _} = perform_job(Deliver, %{delivery_id: again.id})
      assert [nil, "undelivered", nil, "undelivered"] = Enum.map(deliveries(), & &1.escalation)
      assert List.last(deliveries()).escalated_from_id == again.id
    end

    test "a channel removed or moved meanwhile is skipped", %{
      scope: scope,
      telegram: telegram
    } do
      FakePushover.start!(fn _ -> {500, "down"} end)
      {_alert, first} = raised()
      {:error, _} = perform_job(Deliver, %{delivery_id: first.id}, attempt: 1)

      # Telegram put first while Pushover still retries: it is still the next.
      :ok = Notifications.put_channel_first(scope, "telegram")
      assert :ok = perform_job(Escalate, %{delivery_id: first.id})
      assert [_, %Delivery{escalation: "undelivered"} = next] = deliveries()
      assert next.channel_id == telegram.id
    end

    test "a removed first channel hands a pending critical alert to the next at once", %{
      scope: scope,
      telegram: telegram
    } do
      {_alert, first} = raised()
      :ok = Notifications.delete_channel(scope, "pushover")

      assert :ok = perform_job(Deliver, %{delivery_id: first.id})

      assert [%Delivery{status: "cancelled"}, %Delivery{escalation: "undelivered"} = next] =
               deliveries()

      assert next.channel_id == telegram.id
    end

    test "the look for an answer does nothing once its delivery was cancelled" do
      {alert, first} = raised()
      # Raised again before the first went out: the first gives way.
      :ok = Notifications.alert_raised(alert)
      assert :ok = perform_job(Deliver, %{delivery_id: first.id})
      assert Repo.reload!(first).status == "cancelled"

      assert :ok = perform_job(Escalate, %{delivery_id: first.id})
      assert Enum.all?(deliveries(), &(&1.escalation == nil))
    end

    test "the last channel, or a single one, has nothing after it", %{
      scope: scope,
      pushover: pushover
    } do
      :ok = Notifications.put_channel_first(scope, "telegram")

      FakeTelegram.start!(fn "sendMessage", _ ->
        {403, ~s({"ok":false,"description":"blocked"})}
      end)

      refusing_pushover()
      {_alert, first} = raised()
      {:cancel, _} = perform_job(Deliver, %{delivery_id: first.id})
      [_, next] = deliveries()
      assert next.channel_id == pushover.id

      # Pushover, now last, refuses too: nothing is left.
      {:cancel, _} = perform_job(Deliver, %{delivery_id: next.id})
      assert :ok = perform_job(Escalate, %{delivery_id: next.id})
      assert length(deliveries()) == 2

      :ok = Notifications.delete_channel(scope, "telegram")
      {_alert, single} = raised("critical", "fuel_low")
      {:cancel, _} = perform_job(Deliver, %{delivery_id: single.id})
      assert length(deliveries()) == 3
    end

    test "a raise again on the first channel does not cancel the fallback in flight" do
      refusing_pushover()
      {alert, first} = raised()
      {:cancel, _} = perform_job(Deliver, %{delivery_id: first.id})
      [_, next] = deliveries()
      :ok = Notifications.alert_raised(alert)

      assert :ok = perform_job(Deliver, %{delivery_id: next.id})
      assert %Delivery{status: "sent"} = Repo.reload!(next)
    end
  end

  # Trip start and end (#144): the first notification readers may get.
  describe "trip_changed/2" do
    setup do
      %{updates: FakeTelegram.start!()}
    end

    defp wants_trips(scope, attrs \\ %{}) do
      {:ok, _} = Notifications.update_settings(scope, Map.put(attrs, "trip_start_end", "true"))
    end

    test "queues it for everyone who chose it, readers included", %{
      scope: scope,
      owner: owner,
      updates: updates
    } do
      confirmed_channel(scope)
      wants_trips(scope)
      {reader, _} = reader_fixture(owner, "amigo", "Pessoa Leitora")
      rscope = Scope.for_user(reader)
      linked_telegram(rscope, updates)
      wants_trips(rscope)

      # Not chosen (the default), no confirmed channel, suspended: nothing.
      {quiet, _} = reader_fixture(owner, "amigo", "Pessoa Calada")
      linked_telegram(Scope.for_user(quiet), updates)
      {unlinked, _} = reader_fixture(owner, "amigo", "Pessoa Sem Canal")
      wants_trips(Scope.for_user(unlinked))
      {suspended, _} = reader_fixture(owner, "amigo", "Pessoa Suspensa")
      linked_telegram(Scope.for_user(suspended), updates)
      wants_trips(Scope.for_user(suspended))
      {:ok, _} = Accounts.suspend_user(scope, suspended)

      trip = trip_fixture(scope)
      {:ok, started} = Trips.start_trip(scope, trip)

      assert [%{kind: "trip_started"}, %{kind: "trip_started"}] = queued = deliveries()
      assert Enum.map(queued, & &1.user_id) |> Enum.sort() == Enum.sort([owner.id, reader.id])
      assert Enum.all?(queued, &(&1.trip_id == trip.id and &1.alert_id == nil))

      for delivery <- queued,
          do: assert_enqueued(worker: Deliver, args: %{delivery_id: delivery.id})

      {:ok, _} = Trips.finish_trip(scope, started)
      assert [_, _, %{kind: "trip_finished"}, %{kind: "trip_finished"}] = deliveries()
    end

    test "a trip started at its departure time is announced too", %{scope: scope} do
      confirmed_channel(scope)
      wants_trips(scope)
      trip = trip_fixture(scope, %{departure_date: ~D[2026-03-10]})
      later = ~U[2026-03-12 12:00:00Z]
      trip |> Ecto.Changeset.change(inserted_at: ~U[2026-03-01 00:00:00Z]) |> Repo.update!()

      assert [_] = Trips.start_due_trips(later)
      assert [%Delivery{kind: "trip_started"}] = deliveries()
    end

    test "nothing is queued when the state does not change", %{scope: scope} do
      confirmed_channel(scope)
      wants_trips(scope)
      trip = trip_fixture(scope)

      assert {:error, :invalid_state} = Trips.finish_trip(scope, trip)
      assert deliveries() == []
    end

    test "waits for quiet hours, as a warning does", %{scope: scope} do
      confirmed_channel(scope)

      wants_trips(scope, %{
        "quiet_from" => "22:00",
        "quiet_until" => "07:00",
        "time_zone" => "Etc/UTC"
      })

      {:ok, _} = Trips.start_trip(scope, trip_fixture(scope), ~U[2026-03-10 23:30:00Z])

      [delivery] = deliveries()

      assert_enqueued(
        worker: Deliver,
        args: %{delivery_id: delivery.id},
        scheduled_at: ~U[2026-03-11 07:00:00Z]
      )
    end

    test "a reader hears it at once, as the owner does (#153)", %{
      scope: scope,
      owner: owner,
      updates: updates
    } do
      {reader, _} = reader_fixture(owner, "amigo", "Pessoa Leitora")
      linked_telegram(Scope.for_user(reader), updates)
      wants_trips(Scope.for_user(reader))

      {:ok, _} = Trips.start_trip(scope, trip_fixture(scope))

      [delivery] = deliveries()
      assert delivery.user_id == reader.id
      [job] = all_enqueued(worker: Deliver, args: %{delivery_id: delivery.id})
      assert DateTime.diff(job.scheduled_at, DateTime.utc_now()) <= 0
    end

    test "says the trip's name and that it started or ended, nothing more", %{
      scope: scope,
      owner: owner,
      updates: updates
    } do
      confirmed_channel(scope)
      wants_trips(scope)
      {:ok, _} = Accounts.update_locale(scope, owner, %{"locale" => "en"})
      {reader, _} = reader_fixture(owner, "amigo", "Pessoa Leitora")
      rscope = Scope.for_user(reader)
      linked_telegram(rscope, updates)
      wants_trips(rscope)

      {:ok, trip} = Trips.start_trip(scope, trip_fixture(scope, %{name: "Viagem teste"}))
      to_owner = Enum.find(deliveries(), &(&1.user_id == owner.id))
      to_reader = Enum.find(deliveries(), &(&1.user_id == reader.id))

      assert :ok = perform_job(Deliver, %{delivery_id: to_owner.id})

      assert_receive {:pushover, fields}

      assert Map.take(fields, ~w(title message priority timestamp)) == %{
               "title" => "Viagem teste",
               "message" => "The trip started.",
               "priority" => "0"
             }

      assert :ok = perform_job(Deliver, %{delivery_id: to_reader.id})

      assert_receive {:telegram, "sendMessage",
                      %{"chat_id" => "100200300", "text" => "Viagem teste\nA viagem começou."}}

      assert %Delivery{status: "sent"} = Repo.reload!(to_reader)

      {:ok, _} = Trips.finish_trip(scope, trip)
      ended = deliveries() |> Enum.filter(&(&1.user_id == reader.id)) |> List.last()
      assert :ok = perform_job(Deliver, %{delivery_id: ended.id})

      assert_receive {:telegram, "sendMessage", %{"text" => "Viagem teste\nA viagem terminou."}}
    end

    test "a start still waiting when the trip ends gives way to the end", %{scope: scope} do
      confirmed_channel(scope)
      wants_trips(scope)
      {:ok, trip} = Trips.start_trip(scope, trip_fixture(scope))
      {:ok, _} = Trips.finish_trip(scope, trip)
      [started, finished] = deliveries()

      assert :ok = perform_job(Deliver, %{delivery_id: started.id})
      assert Repo.reload!(started).status == "cancelled"
      refute_received {:pushover, _}

      assert :ok = perform_job(Deliver, %{delivery_id: finished.id})
      assert Repo.reload!(finished).status == "sent"
    end

    test "is cancelled for a reader suspended before it went out", %{
      scope: scope,
      owner: owner,
      updates: updates
    } do
      {reader, _} = reader_fixture(owner, "amigo", "Pessoa Leitora")
      rscope = Scope.for_user(reader)
      linked_telegram(rscope, updates)
      wants_trips(rscope)
      {:ok, _} = Trips.start_trip(scope, trip_fixture(scope))
      [delivery] = deliveries()

      {:ok, _} = Accounts.suspend_user(scope, reader)

      assert :ok = perform_job(Deliver, %{delivery_id: delivery.id})
      assert Repo.reload!(delivery).status == "cancelled"
      refute_received {:telegram, "sendMessage", _}
    end

    test "the owner's log names the trip", %{scope: scope} do
      confirmed_channel(scope)
      wants_trips(scope)
      trip = trip_fixture(scope)
      {:ok, _} = Trips.start_trip(scope, trip)

      assert [%Delivery{kind: "trip_started", trip: %{name: "Viagem teste"}}] =
               Notifications.list_deliveries(scope)
    end
  end
end
