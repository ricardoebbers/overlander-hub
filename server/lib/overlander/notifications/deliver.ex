defmodule Overlander.Notifications.Deliver do
  @moduledoc """
  Oban job that sends one logged notification (`Delivery`) through the
  person's channel, Pushover or Telegram, in the person's language: an alert,
  or a trip's name and that it started or ended (#144). A network, Pushover
  or Telegram outage is retried with Oban's backoff, 10 attempts over about
  20 minutes (an alert still bad after that is raised again at 30 minutes); a
  request Pushover or Telegram refuses (a bot the person blocked) is not
  repeated. A critical alert refused, given up on after the last attempt, or
  whose channel was removed goes at once to the person's next channel (#88,
  `Overlander.Notifications.escalate/3`).

  The delivery is cancelled instead when, by the time it would go out, the
  person removed their channel or is no longer active (a suspended reader),
  or a later delivery to them carries the same alert or trip (an alert raised
  again, a trip that ended while its start waited: a night of quiet hours
  ends in one message). A critical alert sent on to the next channel neither
  cancels nor is cancelled that way: it goes out while the first channel
  retries or the alert is raised again. An alert is also cancelled once it
  was answered ("I'm fine", "Resolved"). Critical alerts go with Pushover's high priority,
  which sounds even during the phone's own quiet hours; Telegram has no such
  priority.
  """
  use Oban.Worker, queue: :notifications, max_attempts: 10

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Query

  alias Overlander.Notifications
  alias Overlander.Notifications.{Delivery, Pushover, Telegram}
  alias Overlander.Repo
  alias OverlanderWeb.AlertLabels

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"delivery_id" => id}} = job) do
    case Repo.get(Delivery, id) do
      # The person, the alert or the trip was removed.
      nil ->
        :ok

      %Delivery{status: "queued"} = delivery ->
        deliver(Repo.preload(delivery, [:channel, :user, :trip, alert: :rule]), job)

      _done ->
        :ok
    end
  end

  defp deliver(delivery, job) do
    alert = delivery.alert
    channel = delivery.channel

    cond do
      alert && (alert.resolved_at || alert.acknowledged_at) ->
        finish(delivery, "cancelled", nil)

      delivery.user.status != "active" ->
        finish(delivery, "cancelled", nil)

      channel == nil or channel.confirmed_at == nil ->
        finish(delivery, "cancelled", nil)
        Notifications.escalate(delivery.id, :undelivered)

      superseded?(delivery) ->
        finish(delivery, "cancelled", nil)

      true ->
        delivery |> push() |> result(delivery, job)
    end
  end

  defp superseded?(%Delivery{escalation: nil} = delivery) do
    same =
      if delivery.alert_id,
        do: [alert_id: delivery.alert_id],
        else: [trip_id: delivery.trip_id]

    Repo.exists?(
      from d in Delivery,
        where: ^same,
        where: d.user_id == ^delivery.user_id and d.id > ^delivery.id and is_nil(d.escalation)
    )
  end

  defp superseded?(_sent_on), do: false

  defp push(%Delivery{channel: channel, user: user} = delivery) do
    Gettext.with_locale(user.locale || Overlander.Locales.default(), fn ->
      {title, message} = text(delivery)

      case channel.kind do
        "pushover" ->
          Pushover.push(channel.address, title, message, pushover_options(delivery))

        "telegram" ->
          Telegram.send_message(channel.address, title <> "\n" <> message)
      end
    end)
  end

  defp text(%Delivery{kind: "alert", alert: alert}) do
    {AlertLabels.rule_name(alert.rule.key),
     AlertLabels.severity(alert.severity) <>
       ": " <> AlertLabels.number(alert.value, alert.rule.field)}
  end

  defp text(%Delivery{kind: "trip_started", trip: trip}),
    do: {trip.name, gettext("The trip started.")}

  defp text(%Delivery{kind: "trip_finished", trip: trip}),
    do: {trip.name, gettext("The trip ended.")}

  defp pushover_options(%Delivery{kind: "alert", alert: alert}),
    do: [
      priority: if(alert.severity == "critical", do: 1, else: 0),
      timestamp: alert.last_raised_at
    ]

  defp pushover_options(_trip), do: []

  defp result(:ok, delivery, _job), do: finish(delivery, "sent", nil)

  defp result({:error, {:rejected, reason}}, delivery, _job) do
    finish(delivery, "refused", reason)
    :ok = Notifications.escalate(delivery.id, :undelivered)
    {:cancel, reason}
  end

  defp result({:error, reason}, delivery, job) do
    last? = job.attempt >= job.max_attempts

    finish(
      delivery,
      if(last?, do: "failed", else: "queued"),
      error_text(reason, delivery.channel.kind)
    )

    if last?, do: :ok = Notifications.escalate(delivery.id, :undelivered)
    {:error, reason}
  end

  defp finish(delivery, status, error) do
    sent_at = if status == "sent", do: DateTime.utc_now(:second)

    delivery
    |> Ecto.Changeset.change(status: status, error: error, sent_at: sent_at)
    |> Repo.update!()

    :ok
  end

  defp error_text(:unavailable, "pushover"), do: "Pushover unreachable"
  defp error_text(:not_configured, "pushover"), do: "PUSHOVER_APP_TOKEN is not set"
  defp error_text(:unavailable, "telegram"), do: "Telegram unreachable"
  defp error_text(:not_configured, "telegram"), do: "TELEGRAM_BOT_TOKEN is not set"
end
