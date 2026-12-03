defmodule Overlander.Notifications do
  @moduledoc """
  Notifications (#25): a person's channel (a Pushover user key, confirmed by a
  code sent to it, or a Telegram chat, linked by a code the person sends to the
  bot, #89), their preferences (which alerts, trip start and end, quiet
  hours), and the delivery of what they chose through Oban with retries,
  logged per person.

  `alert_raised/2` is called by `Overlander.Alerts` each time an alert is
  raised. Alerts are about the car and the hub (power station, phone,
  Starlink, OBD): they are the owner's, like the alerts and health pages,
  whatever a reader's access profile allows (#94).

  `trip_changed/2` is called by `Overlander.Trips` when a trip starts or ends:
  everyone who chose to hear it, readers included, gets the trip's name and
  that it started or ended (#144). Nothing else: no position or place, so no
  access profile has anything to restrict.

  Channel and preference functions act on the scope's own person only, owner
  or reader.
  """

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Query

  alias Ecto.Multi
  alias Overlander.Accounts.{Scope, User}
  alias Overlander.Alerts.Alert
  alias Overlander.Dashboard
  alias Overlander.Notifications.{Channel, Deliver, Delivery, Pushover, Settings, Telegram}
  alias Overlander.Repo
  alias Overlander.Trips.Trip

  @code_ttl_s 15 * 60
  @max_code_attempts 5
  @log_size 20
  # getUpdates pages of up to 100 messages read per check.
  @telegram_pages 10

  # ── Channel ────────────────────────────────────────────────────────────

  @doc "The person's channel, or nil."
  @spec get_channel(Scope.t()) :: Channel.t() | nil
  def get_channel(%Scope{user: %User{id: id}}), do: Repo.get_by(Channel, user_id: id)

  @doc "Changeset for the key form."
  def change_channel(channel \\ %Channel{}, attrs \\ %{}),
    do: Ecto.Changeset.cast(channel, attrs, [:address])

  @doc """
  Saves the person's Pushover user key, unconfirmed, and sends it a 6-digit
  code valid for 15 minutes. Sending again replaces the key and the code.
  """
  @spec send_code(Scope.t(), map()) ::
          {:ok, Channel.t()}
          | {:error,
             Ecto.Changeset.t() | :not_configured | :unavailable | {:rejected, String.t()}}
  def send_code(%Scope{user: %User{} = user} = scope, attrs) do
    # shortcut: no limit on codes sent, readers included (#144), revisit before
    # inviting readers who could misuse it (#150)
    <<n::32>> = :crypto.strong_rand_bytes(4)
    code = n |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0")
    channel = get_channel(scope) || %Channel{user_id: user.id}
    now = DateTime.utc_now(:second)
    changeset = Channel.address_changeset(channel, attrs, hash(code), now)

    with true <- changeset.valid? || {:error, %{changeset | action: :validate}},
         :ok <- push_code(changeset, user, code) do
      Repo.insert_or_update(changeset)
    end
  end

  defp push_code(changeset, user, code) do
    Gettext.with_locale(user.locale || Overlander.Locales.default(), fn ->
      Pushover.push(
        Ecto.Changeset.get_field(changeset, :address),
        "Overlander",
        gettext("Your confirmation code: %{code}", code: code)
      )
    end)
  end

  @doc """
  Confirms the person's channel with the code sent to it. A code works for 15
  minutes and #{@max_code_attempts} tries; after that, or with no code sent,
  the answer is `:expired`.
  """
  @spec confirm(Scope.t(), String.t()) :: {:ok, Channel.t()} | {:error, :expired | :wrong_code}
  def confirm(%Scope{user: %User{id: user_id}}, code) when is_binary(code) do
    now = DateTime.utc_now(:second)

    # The try is counted first, in one statement, so parallel guesses cannot
    # get past the limit.
    from(c in Channel,
      where:
        c.user_id == ^user_id and c.kind == "pushover" and not is_nil(c.code_hash) and
          c.code_attempts < ^@max_code_attempts,
      select: c
    )
    |> Repo.update_all(inc: [code_attempts: 1])
    |> case do
      {1, [channel]} ->
        cond do
          DateTime.diff(now, channel.code_sent_at) > @code_ttl_s ->
            {:error, :expired}

          Plug.Crypto.secure_compare(hash(String.trim(code)), channel.code_hash) ->
            channel
            |> Ecto.Changeset.change(confirmed_at: now, code_hash: nil, code_attempts: 0)
            |> Repo.update()

          true ->
            {:error, :wrong_code}
        end

      {0, []} ->
        {:error, :expired}
    end
  end

  @doc """
  Starts linking the person's Telegram (#89): their channel becomes a Telegram
  one waiting for a one-time code, valid for 15 minutes, that they send to the
  bot (the `t.me` link with the bot's username does it in one tap). Returns
  the code, which is not stored (only its hash), and the bot's username.

  Anyone can write to the bot, so the code is 128 random bits: guessing a
  waiting code would send someone's alerts to a stranger's chat.
  """
  @spec start_telegram(Scope.t()) ::
          {:ok, %{code: String.t(), bot: String.t()}} | {:error, Telegram.error()}
  def start_telegram(%Scope{user: %User{} = user} = scope) do
    with {:ok, bot} <- Telegram.bot_username() do
      code = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

      {:ok, _} =
        (get_channel(scope) || %Channel{user_id: user.id})
        |> Channel.telegram_changeset(hash(code), DateTime.utc_now(:second))
        |> Repo.insert_or_update()

      {:ok, %{code: code, bot: bot}}
    end
  end

  @doc """
  Reads what people sent to the bot and links each private chat that sent a
  waiting code, whoever the code belongs to: the code is the proof. Reading
  confirms the messages to Telegram, which then drops them. Answers for the
  scope's person: their channel once linked, `:waiting` while their code is
  still valid, `:expired` once it is not or when no link was started.
  """
  @spec check_telegram(Scope.t()) ::
          {:ok, Channel.t()} | {:error, :waiting | :expired | Telegram.error()}
  def check_telegram(%Scope{} = scope) do
    with :ok <- read_telegram(0, @telegram_pages) do
      telegram_state(get_channel(scope), DateTime.utc_now(:second))
    end
  end

  defp telegram_state(%Channel{kind: "telegram", confirmed_at: %DateTime{}} = channel, _now),
    do: {:ok, channel}

  defp telegram_state(%Channel{kind: "telegram", code_hash: <<_::binary>>} = channel, now) do
    if DateTime.diff(now, channel.code_sent_at) > @code_ttl_s,
      do: {:error, :expired},
      else: {:error, :waiting}
  end

  defp telegram_state(_channel, _now), do: {:error, :expired}

  # Each page confirms the one before; an empty page ends the read.
  defp read_telegram(_offset, 0), do: :ok

  defp read_telegram(offset, pages) do
    with {:ok, messages, next} <- Telegram.updates(offset) do
      Enum.each(messages, &link_telegram/1)
      if next == offset, do: :ok, else: read_telegram(next, pages - 1)
    end
  end

  # "/start CODE" from the t.me link, or the code pasted on its own.
  defp link_telegram({chat_id, text}) do
    with [_, code] <- Regex.run(~r/\A(?:\/start\s+)?([A-Za-z0-9_-]{22})\z/, String.trim(text)) do
      now = DateTime.utc_now(:second)
      since = DateTime.add(now, -@code_ttl_s)

      from(c in Channel,
        where:
          c.kind == "telegram" and c.code_hash == ^hash(code) and is_nil(c.confirmed_at) and
            c.code_sent_at >= ^since
      )
      |> Repo.update_all(
        set: [address: chat_id, confirmed_at: now, code_hash: nil, updated_at: now]
      )
    end
  end

  @doc "Removes the person's channel; nothing more is sent to it."
  @spec delete_channel(Scope.t()) :: :ok
  def delete_channel(%Scope{user: %User{id: id}}) do
    Repo.delete_all(from c in Channel, where: c.user_id == ^id)
    :ok
  end

  # ── Preferences ────────────────────────────────────────────────────────

  @doc "The person's preferences, or the defaults."
  @spec get_settings(Scope.t()) :: Settings.t()
  def get_settings(%Scope{user: %User{id: id}}),
    do: Repo.get_by(Settings, user_id: id) || %Settings{user_id: id}

  @doc "Changeset for the preferences form."
  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  @spec update_settings(Scope.t(), map()) :: {:ok, Settings.t()} | {:error, Ecto.Changeset.t()}
  def update_settings(%Scope{} = scope, attrs) do
    scope |> get_settings() |> Settings.changeset(attrs) |> Repo.insert_or_update()
  end

  # ── Delivery ───────────────────────────────────────────────────────────

  @doc """
  Queues a notification of `alert` for each person who wants it and has a
  confirmed channel. A warning raised during someone's quiet hours waits until
  they end; a critical alert goes at once. When a raise is queued behind an
  earlier one of the same alert (quiet hours, retries), only the latest goes
  out (see `Overlander.Notifications.Deliver`).
  """
  @spec alert_raised(Alert.t(), DateTime.t()) :: :ok
  def alert_raised(%Alert{} = alert, now \\ DateTime.utc_now()) do
    # Alerts go to the owner only, whatever a reader's access profile allows (#94).
    from(c in Channel,
      join: u in assoc(c, :user),
      left_join: s in Settings,
      on: s.user_id == u.id,
      where: not is_nil(c.confirmed_at) and u.role == "owner" and u.status == "active",
      select: {c, s}
    )
    |> Repo.all()
    |> Enum.map(fn {channel, settings} -> {channel, settings || %Settings{}} end)
    |> Enum.filter(fn {_channel, settings} -> Settings.wants?(settings, alert.severity) end)
    |> Enum.each(fn {channel, settings} ->
      queue(
        %Delivery{alert_id: alert.id, severity: alert.severity},
        channel,
        if(alert.severity == "warning", do: Settings.quiet_until(settings, now))
      )
    end)
  end

  @doc """
  Queues "the trip started" (`trip` in progress) or "the trip ended" (`trip`
  finished) for each active person, owner or reader, who chose to hear it and
  has a confirmed channel. A reader whose view is delayed hears it once their
  dashboard shows it (`Overlander.Dashboard.visible_at/3`); then it waits for
  the person's quiet hours, as a warning does. Called by `Overlander.Trips` in the transaction that changes the
  trip's state.
  """
  @spec trip_changed(Trip.t(), DateTime.t()) :: :ok
  def trip_changed(%Trip{state: state} = trip, now \\ DateTime.utc_now()) do
    kind = if state == "in_progress", do: "trip_started", else: "trip_finished"

    from(c in Channel,
      join: u in assoc(c, :user),
      join: s in Settings,
      on: s.user_id == u.id,
      where: not is_nil(c.confirmed_at) and u.status == "active" and s.trip_start_end,
      select: {c, s, u}
    )
    |> Repo.all()
    |> Enum.each(fn {channel, settings, user} ->
      queue(
        %Delivery{kind: kind, trip_id: trip.id},
        channel,
        trip_wait(user, settings, trip, now)
      )
    end)
  end

  # A delayed reader hears of it when their dashboard shows it, not before;
  # then quiet hours, as for a warning.
  defp trip_wait(user, settings, trip, now) do
    visible = Dashboard.visible_at(user, now, trip)

    case Settings.quiet_until(settings, visible) do
      nil -> if DateTime.compare(visible, now) == :gt, do: visible
      quiet_end -> quiet_end
    end
  end

  defp queue(%Delivery{} = delivery, channel, wait_until) do
    {:ok, _} =
      Multi.new()
      |> Multi.insert(:delivery, %{delivery | user_id: channel.user_id, channel_id: channel.id})
      |> Oban.insert(:job, fn %{delivery: delivery} ->
        Deliver.new(%{delivery_id: delivery.id}, scheduled_at: wait_until)
      end)
      |> Repo.transaction()
  end

  @doc "The latest notifications sent or queued, newest first (owner only)."
  @spec list_deliveries(Scope.t()) :: [Delivery.t()]
  def list_deliveries(%Scope{} = scope) do
    if Scope.owner?(scope) do
      from(d in Delivery,
        order_by: [desc: d.inserted_at, desc: d.id],
        limit: @log_size,
        preload: [:user, :trip, alert: :rule]
      )
      |> Repo.all()
    else
      []
    end
  end

  defp hash(code), do: :crypto.hash(:sha256, code)
end
