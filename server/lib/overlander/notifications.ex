defmodule Overlander.Notifications do
  @moduledoc """
  Notifications (#25): a person's channel (a Pushover user key, confirmed by a
  code sent to it), their preferences (which alerts, quiet hours), and the
  delivery of raised alerts through Oban with retries, logged per person.

  `alert_raised/2` is called by `Overlander.Alerts` each time an alert is
  raised. Alerts, the only kind of notification so far, are about the car and
  the hub (power station, phone, Starlink, OBD): they are the owner's, like
  the alerts and health pages, whatever a reader's access profile allows.
  Readers get no notification until a kind made for them exists (#94).

  Channel and preference functions act on the scope's own person only.
  """

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Query

  alias Ecto.Multi
  alias Overlander.Accounts.{Scope, User}
  alias Overlander.Alerts.Alert
  alias Overlander.Notifications.{Channel, Deliver, Delivery, Pushover, Settings}
  alias Overlander.Repo

  @code_ttl_s 15 * 60
  @max_code_attempts 5
  @log_size 20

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
        c.user_id == ^user_id and not is_nil(c.code_hash) and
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
    |> Enum.each(fn {channel, settings} ->
      queue(alert, channel, settings || %Settings{}, now)
    end)
  end

  defp queue(alert, channel, settings, now) do
    if Settings.wants?(settings, alert.severity) do
      wait_until = if alert.severity == "warning", do: Settings.quiet_until(settings, now)

      {:ok, _} =
        Multi.new()
        |> Multi.insert(:delivery, %Delivery{
          user_id: channel.user_id,
          alert_id: alert.id,
          channel_id: channel.id,
          severity: alert.severity
        })
        |> Oban.insert(:job, fn %{delivery: delivery} ->
          Deliver.new(%{delivery_id: delivery.id}, scheduled_at: wait_until)
        end)
        |> Repo.transaction()
    end
  end

  @doc "The latest notifications sent or queued, newest first (owner only)."
  @spec list_deliveries(Scope.t()) :: [Delivery.t()]
  def list_deliveries(%Scope{} = scope) do
    if Scope.owner?(scope) do
      from(d in Delivery,
        order_by: [desc: d.inserted_at, desc: d.id],
        limit: @log_size,
        preload: [:user, alert: :rule]
      )
      |> Repo.all()
    else
      []
    end
  end

  defp hash(code), do: :crypto.hash(:sha256, code)
end
