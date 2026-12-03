defmodule Overlander.Notifications.Deliver do
  @moduledoc """
  Oban job that sends one logged notification (`Delivery`) through the
  person's channel, Pushover or Telegram, in the person's language. A network,
  Pushover or Telegram outage is retried with
  Oban's backoff, 10 attempts over about 20 minutes (an alert still bad
  after that is raised again at 30 minutes); a request Pushover or Telegram
  refuses (a bot the person blocked) is not repeated. The delivery is cancelled instead when, by the time
  it would go out, the alert was answered ("I'm fine", "Resolved"), the
  person removed their channel, or the alert was raised again for them (the
  later delivery carries it, so a night of quiet hours ends in one message). Critical alerts go with Pushover's high
  priority, which sounds even during the phone's own quiet hours;
  Telegram has no such priority.
  """
  use Oban.Worker, queue: :notifications, max_attempts: 10

  import Ecto.Query

  alias Overlander.Notifications.{Delivery, Pushover, Telegram}
  alias Overlander.Repo
  alias OverlanderWeb.AlertLabels

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"delivery_id" => id}} = job) do
    case Repo.get(Delivery, id) do
      # The person or the alert was removed.
      nil ->
        :ok

      %Delivery{status: "queued"} = delivery ->
        deliver(Repo.preload(delivery, [:channel, :user, alert: :rule]), job)

      _done ->
        :ok
    end
  end

  defp deliver(delivery, job) do
    alert = delivery.alert
    channel = delivery.channel

    cond do
      alert.resolved_at || alert.acknowledged_at ->
        finish(delivery, "cancelled", nil)

      channel == nil or channel.confirmed_at == nil ->
        finish(delivery, "cancelled", nil)

      superseded?(delivery) ->
        finish(delivery, "cancelled", nil)

      true ->
        delivery |> push() |> result(delivery, job)
    end
  end

  defp superseded?(delivery) do
    Repo.exists?(
      from d in Delivery,
        where:
          d.alert_id == ^delivery.alert_id and d.user_id == ^delivery.user_id and
            d.id > ^delivery.id
    )
  end

  defp push(%Delivery{alert: alert, channel: channel, user: user}) do
    Gettext.with_locale(user.locale || Overlander.Locales.default(), fn ->
      title = AlertLabels.rule_name(alert.rule.key)

      message =
        AlertLabels.severity(alert.severity) <>
          ": " <> AlertLabels.number(alert.value, alert.rule.field)

      case channel.kind do
        "pushover" ->
          Pushover.push(channel.address, title, message,
            priority: if(alert.severity == "critical", do: 1, else: 0),
            timestamp: alert.last_raised_at
          )

        "telegram" ->
          Telegram.send_message(channel.address, title <> "\n" <> message)
      end
    end)
  end

  defp result(:ok, delivery, _job), do: finish(delivery, "sent", nil)

  defp result({:error, {:rejected, reason}}, delivery, _job) do
    finish(delivery, "failed", reason)
    {:cancel, reason}
  end

  defp result({:error, reason}, delivery, job) do
    status = if job.attempt >= job.max_attempts, do: "failed", else: "queued"
    finish(delivery, status, error_text(reason, delivery.channel.kind))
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
