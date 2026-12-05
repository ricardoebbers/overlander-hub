defmodule Overlander.Notifications do
  @moduledoc """
  Notifications (#25): a person's channels (a Pushover user key, confirmed by
  a code sent to it, and a Telegram chat, linked by a code the person sends to
  the bot, #89), in the order the person chooses, their preferences (which
  alerts, trip start and end, quiet hours), and the delivery of what they
  chose through Oban with retries, logged per person. Everything goes to the
  person's first confirmed channel; a critical alert falls back to the next
  one when it is not delivered or not answered in time (#88, `escalate/3`).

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

  alias Overlander.Notifications.{
    Channel,
    Deliver,
    Delivery,
    Escalate,
    Pushover,
    Settings,
    Telegram
  }

  alias Overlander.Repo
  alias Overlander.Trips.Trip

  @code_ttl_s 15 * 60
  @max_code_attempts 5
  # Replaced Pushover codes remembered per channel, newest first (#206).
  @replaced_codes_kept 5
  @log_size 20
  # getUpdates pages of up to 100 messages read per check.
  @telegram_pages 10

  # ── Channel ────────────────────────────────────────────────────────────

  @doc ~s(The person's channel of `kind` ("pushover" or "telegram"\), or nil.)
  @spec get_channel(Scope.t(), String.t()) :: Channel.t() | nil
  def get_channel(%Scope{user: %User{id: id}}, kind),
    do: Repo.get_by(Channel, user_id: id, kind: kind)

  @doc "The person's channels, confirmed or not, in their order (see `Channel`)."
  @spec list_channels(Scope.t()) :: [Channel.t()]
  def list_channels(%Scope{user: %User{id: id}}) do
    Repo.all(from c in Channel, where: c.user_id == ^id, order_by: ^channel_order())
  end

  # The person's order: their choice, then the order of confirmation.
  defp channel_order, do: [asc: :position, asc_nulls_last: :confirmed_at, asc: :id]

  @doc """
  Puts the person's channel of `kind` first; the others keep their order.
  Does nothing when they have no channel of that kind.
  """
  @spec put_channel_first(Scope.t(), String.t()) :: :ok
  def put_channel_first(%Scope{user: %User{id: id}}, kind) do
    first = Repo.one(from c in Channel, where: c.user_id == ^id, select: min(c.position))

    if first do
      from(c in Channel, where: c.user_id == ^id and c.kind == ^kind)
      |> Repo.update_all(set: [position: first - 1, updated_at: DateTime.utc_now(:second)])
    end

    :ok
  end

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
  def send_code(%Scope{user: %User{} = user}, attrs) do
    # shortcut: no limit on codes sent, readers included (#144), revisit before
    # inviting readers who could misuse it (#150)
    <<n::32>> = :crypto.strong_rand_bytes(4)
    code = n |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0")
    now = DateTime.utc_now(:second)
    changeset = Channel.address_changeset(%Channel{user_id: user.id}, attrs, hash(code), now)

    with true <- changeset.valid? || {:error, %{changeset | action: :validate}},
         :ok <- push_code(changeset, user, code) do
      put_channel(changeset)
    end
  end

  # The person's one channel of the changeset's kind, inserted or replaced in
  # one statement, so two taps at once (two tabs, #190) cannot both insert:
  # the last to write wins, and its code is the one that works. The row keeps
  # its id and its place in the person's order. A Pushover row also keeps the
  # hash of the code it replaced, read in the same statement, before those it
  # kept already: across tabs, or a send tapped again while pushes are slow,
  # the code pushed last may be one replaced, and typed it is answered so
  # (#195, #206). A Telegram page holds its own code, so Telegram keeps none.
  # The list is every field the two changesets set.
  # shortcut: only the last 5 replaced codes are kept, an older one is "wrong"
  # and uses a try, revisit with #243
  defp put_channel(changeset) do
    Repo.insert(changeset,
      on_conflict:
        from(c in Channel,
          update: [
            set: [
              replaced_code_hashes:
                fragment(
                  "CASE WHEN ? = 'pushover' THEN (array_remove(array_prepend(?, ?), NULL))[1:?] ELSE '{}' END",
                  c.kind,
                  c.code_hash,
                  c.replaced_code_hashes,
                  ^@replaced_codes_kept
                ),
              address: fragment("EXCLUDED.address"),
              code_hash: fragment("EXCLUDED.code_hash"),
              code_sent_at: fragment("EXCLUDED.code_sent_at"),
              code_attempts: fragment("EXCLUDED.code_attempts"),
              confirmed_at: fragment("EXCLUDED.confirmed_at"),
              updated_at: fragment("EXCLUDED.updated_at")
            ]
          ]
        ),
      conflict_target: [:user_id, :kind],
      returning: true
    )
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
  minutes and #{@max_code_attempts} tries; after that, with no code sent, or
  when another key's code replaced it while it was checked, the answer is
  `:expired`. A code a later send replaced (another tab, #195, or a send
  tapped again, #206), up to the last #{@replaced_codes_kept}, is answered `:replaced` and
  uses no try: it can never confirm, so it is no guess. A guess spends no try
  only when it hits one of those codes, which went to the person's phone, not
  to whoever guesses: #{@replaced_codes_kept} chances in a million per guess, so the tries
  still bound the guesses.
  """
  @spec confirm(Scope.t(), String.t()) ::
          {:ok, Channel.t()} | {:error, :expired | :replaced | :wrong_code}
  def confirm(%Scope{user: %User{id: user_id}}, code) when is_binary(code) do
    now = DateTime.utc_now(:second)
    typed = hash(String.trim(code))

    # The try is counted first, in one statement, so parallel guesses cannot
    # get past the limit; only a replaced code, and not the current one,
    # counts none.
    from(c in Channel,
      where:
        c.user_id == ^user_id and c.kind == "pushover" and not is_nil(c.code_hash) and
          c.code_attempts < ^@max_code_attempts,
      select: c,
      update: [
        set: [
          code_attempts:
            fragment(
              "? + CASE WHEN ? = ANY(?) AND ? <> ? THEN 0 ELSE 1 END",
              c.code_attempts,
              ^typed,
              c.replaced_code_hashes,
              c.code_hash,
              ^typed
            )
        ]
      ]
    )
    |> Repo.update_all([])
    |> case do
      {1, [channel]} -> compare_code(channel, typed, now)
      {0, []} -> {:error, :expired}
    end
  end

  defp compare_code(%Channel{} = channel, typed, now) do
    cond do
      DateTime.diff(now, channel.code_sent_at) > @code_ttl_s -> {:error, :expired}
      Plug.Crypto.secure_compare(typed, channel.code_hash) -> confirm_compared(channel, now)
      replaced?(channel, typed) -> {:error, :replaced}
      true -> {:error, :wrong_code}
    end
  end

  defp replaced?(%Channel{replaced_code_hashes: replaced}, typed),
    do: Enum.any?(replaced, &Plug.Crypto.secure_compare(typed, &1))

  # Only while the row still holds the key and code just compared: a "Send
  # code" for another key in between (another tab, #196) must not be
  # confirmed by the old key's code. Lost that way, the code is void.
  defp confirm_compared(%Channel{} = channel, now) do
    from(c in Channel,
      where:
        c.id == ^channel.id and c.address == ^channel.address and
          c.code_hash == ^channel.code_hash,
      select: c
    )
    |> Repo.update_all(
      set: [
        confirmed_at: now,
        code_hash: nil,
        replaced_code_hashes: [],
        code_attempts: 0,
        updated_at: now
      ]
    )
    |> case do
      {1, [confirmed]} -> {:ok, confirmed}
      {0, []} -> {:error, :expired}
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
  def start_telegram(%Scope{user: %User{} = user}) do
    with {:ok, bot} <- Telegram.bot_username() do
      code = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

      {:ok, _} =
        %Channel{user_id: user.id}
        |> Channel.telegram_changeset(hash(code), DateTime.utc_now(:second))
        |> put_channel()

      {:ok, %{code: code, bot: bot}}
    end
  end

  @doc """
  Reads what people sent to the bot and links each private chat that sent a
  waiting code, whoever the code belongs to: the code is the proof. Reading
  confirms the messages to Telegram, which then drops them. Answers for the
  scope's person and the `code` their page shows: their channel once linked,
  whichever code linked it; `:waiting` while that code is still valid;
  `:replaced` while a link started since (another tab, #195) waits on another
  code; `:expired` once the code is no longer valid or when no link was
  started.
  """
  @spec check_telegram(Scope.t(), String.t()) ::
          {:ok, Channel.t()} | {:error, :waiting | :replaced | :expired | Telegram.error()}
  def check_telegram(%Scope{} = scope, code) when is_binary(code) do
    with :ok <- read_telegram(0, @telegram_pages) do
      telegram_state(get_channel(scope, "telegram"), hash(code), DateTime.utc_now(:second))
    end
  end

  defp telegram_state(%Channel{kind: "telegram", confirmed_at: %DateTime{}} = channel, _, _),
    do: {:ok, channel}

  defp telegram_state(%Channel{kind: "telegram", code_hash: <<_::binary>>} = channel, hash, now) do
    cond do
      DateTime.diff(now, channel.code_sent_at) > @code_ttl_s -> {:error, :expired}
      Plug.Crypto.secure_compare(hash, channel.code_hash) -> {:error, :waiting}
      true -> {:error, :replaced}
    end
  end

  defp telegram_state(_channel, _hash, _now), do: {:error, :expired}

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

  @doc "Removes the person's channel of `kind`; nothing more is sent to it."
  @spec delete_channel(Scope.t(), String.t()) :: :ok
  def delete_channel(%Scope{user: %User{id: id}}, kind) do
    Repo.delete_all(from c in Channel, where: c.user_id == ^id and c.kind == ^kind)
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
  confirmed channel, on their first one. A warning raised during someone's
  quiet hours waits until they end; a critical alert goes at once and, unless
  answered within the person's `escalate_after_min`, also to their next
  channel (`escalate/3`). When a raise is queued behind an earlier one of the
  same alert (quiet hours, retries), only the latest goes out (see
  `Overlander.Notifications.Deliver`).
  """
  @spec alert_raised(Alert.t(), DateTime.t()) :: :ok
  def alert_raised(%Alert{} = alert, now \\ DateTime.utc_now()) do
    # Alerts go to the owner only, whatever a reader's access profile allows (#94).
    from([c, u] in first_channels(), where: u.role == "owner")
    |> Repo.all()
    |> Enum.uniq_by(fn {channel, _settings} -> channel.user_id end)
    |> Enum.map(fn {channel, settings} -> {channel, settings || %Settings{}} end)
    |> Enum.filter(fn {_channel, settings} -> Settings.wants?(settings, alert.severity) end)
    |> Enum.each(fn {channel, settings} ->
      queue(
        %Delivery{alert_id: alert.id, severity: alert.severity},
        channel,
        if(alert.severity == "warning", do: Settings.quiet_until(settings, now)),
        settings,
        now
      )
    end)
  end

  # Every active person's confirmed channels with their settings, each
  # person's in their order, so `Enum.uniq_by/2` on the person keeps the first.
  defp first_channels do
    from(c in Channel,
      join: u in assoc(c, :user),
      left_join: s in Settings,
      on: s.user_id == u.id,
      where: not is_nil(c.confirmed_at) and u.status == "active",
      order_by: [asc: c.user_id, asc: c.position, asc: c.confirmed_at, asc: c.id],
      select: {c, s}
    )
  end

  @doc """
  Sends the critical alert of `delivery_id` on, at once, to the person's next
  channel (#88): the first confirmed one, in their order, that this raise of
  the alert has not reached yet, so a channel removed or moved meanwhile is
  skipped and the chain never goes back.

  `:undelivered` comes from `Deliver` (the provider refused it, the retries
  gave up, or its channel was removed). `:unanswered` comes from `Escalate`
  after the person's `escalate_after_min`: it does nothing for a delivery that
  was cancelled (answered first, or a later raise took its place), and is
  logged as "undelivered" when the delivery has not gone out.

  Nothing happens when the alert was answered ("I'm fine", "Resolved") or is
  no longer critical, when the person is no longer active, or when no channel
  is left. Each raise reaches a channel at most once, whichever path sends it
  on (a unique index); the next raise of the alert starts again from the
  first channel.
  """
  @spec escalate(integer(), :undelivered | :unanswered, DateTime.t()) :: :ok
  def escalate(delivery_id, why, now \\ DateTime.utc_now())
      when why in [:undelivered, :unanswered] do
    with %Delivery{kind: "alert", severity: "critical"} = source <-
           Repo.get(Delivery, delivery_id),
         true <- why == :undelivered or source.status != "cancelled",
         %Alert{severity: "critical", acknowledged_at: nil, resolved_at: nil} <-
           Repo.get(Alert, source.alert_id),
         root_id = source.escalated_from_id || source.id,
         %Channel{} = next <- next_channel(source.user_id, root_id) do
      queue(
        %Delivery{
          alert_id: source.alert_id,
          severity: "critical",
          escalated_from_id: root_id,
          escalation:
            if(why == :unanswered and source.status == "sent",
              do: "unanswered",
              else: "undelivered"
            )
        },
        next,
        nil,
        Repo.get_by(Settings, user_id: source.user_id) || %Settings{},
        now
      )
    end

    :ok
  end

  # The person's first confirmed channel, in their order, that the raise
  # (its first delivery `root_id` and what was sent on from it) has not used.
  defp next_channel(user_id, root_id) do
    used =
      Repo.all(
        from d in Delivery,
          where: d.id == ^root_id or d.escalated_from_id == ^root_id,
          select: d.channel_id
      )

    from(c in Channel,
      join: u in assoc(c, :user),
      where: c.user_id == ^user_id and not is_nil(c.confirmed_at) and u.status == "active",
      order_by: ^channel_order()
    )
    |> Repo.all()
    |> Enum.find(&(&1.id not in used))
  end

  @doc """
  Queues "the trip started" (`trip` in progress) or "the trip ended" (`trip`
  finished) for each active person, owner or reader, who chose to hear it and
  has a confirmed channel. It waits for the person's quiet hours, as a
  warning does. Called by `Overlander.Trips` in the transaction that changes the
  trip's state.
  """
  @spec trip_changed(Trip.t(), DateTime.t()) :: :ok
  def trip_changed(%Trip{state: state} = trip, now \\ DateTime.utc_now()) do
    kind = if state == "in_progress", do: "trip_started", else: "trip_finished"

    from([c, u, s] in first_channels(), where: s.trip_start_end)
    |> Repo.all()
    |> Enum.uniq_by(fn {channel, _settings} -> channel.user_id end)
    |> Enum.each(fn {channel, settings} ->
      queue(
        %Delivery{kind: kind, trip_id: trip.id},
        channel,
        Settings.quiet_until(settings, now),
        settings,
        now
      )
    end)
  end

  # The delivery, its send and, for a critical alert, the look for an answer
  # after the person's `escalate_after_min` (`Escalate`), in one transaction.
  # A second fallback of one raise to one channel breaks a unique index and
  # is dropped.
  # A real minute, except in the browser journeys, which set a few seconds
  # (`ESCALATION_MINUTE_MS`, read only in dev) so as not to wait for one.
  defp escalation_minute_ms, do: Overlander.Config.get(:escalation_minute_ms, 60_000)

  defp queue(%Delivery{} = delivery, channel, wait_until, settings, now) do
    delivery = %{delivery | user_id: channel.user_id, channel_id: channel.id}

    escalate_at =
      if delivery.severity == "critical" and settings.escalate_after_min > 0,
        do: DateTime.add(now, settings.escalate_after_min * escalation_minute_ms(), :millisecond)

    Multi.new()
    |> Multi.insert(
      :delivery,
      delivery
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint([:escalated_from_id, :channel_id])
    )
    |> Oban.insert(:job, fn %{delivery: delivery} ->
      Deliver.new(%{delivery_id: delivery.id}, scheduled_at: wait_until)
    end)
    |> Multi.run(:escalate, fn _repo, %{delivery: delivery} ->
      if escalate_at,
        do: Oban.insert(Escalate.new(%{delivery_id: delivery.id}, scheduled_at: escalate_at)),
        else: {:ok, nil}
    end)
    |> Repo.transaction()
    |> case do
      {:ok, _} -> :ok
      {:error, :delivery, %Ecto.Changeset{}, _} when delivery.escalation != nil -> :ok
    end
  end

  @doc "The latest notifications sent or queued, newest first (owner only)."
  @spec list_deliveries(Scope.t()) :: [Delivery.t()]
  def list_deliveries(%Scope{} = scope) do
    if Scope.owner?(scope) do
      from(d in Delivery,
        order_by: [desc: d.inserted_at, desc: d.id],
        limit: @log_size,
        preload: [:user, :trip, :channel, alert: :rule]
      )
      |> Repo.all()
    else
      []
    end
  end

  defp hash(code), do: :crypto.hash(:sha256, code)
end
