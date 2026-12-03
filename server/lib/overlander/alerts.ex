defmodule Overlander.Alerts do
  @moduledoc """
  Alert engine (AL-01..AL-04). Rules live in the database and the owner tunes
  them. Each new reading is checked against the enabled rules of its source
  that apply now (on the road or parked, from the day plan):

    * a value must stay past a threshold for the rule's minimum duration,
      measured on reading timestamps, before anything is raised;
    * a rule has at most one open alert. While it stays bad, the alert is
      raised again at most every 30 minutes, or at once when it gets worse
      (warning → critical); a new alert after "Resolved" waits for the same
      30 minutes unless it is worse;
    * "I'm fine" keeps the alert open but quiet until it gets worse;
      "Resolved" closes it.

  Every raise, "I'm fine" and "Resolved" is broadcast as `{:alert, alert}`;
  every raise is also handed to `Overlander.Notifications.alert_raised/2`.
  """

  import Ecto.Query

  alias Overlander.Accounts.Scope
  alias Overlander.Alerts.{Alert, Rule}
  alias Overlander.Notifications
  alias Overlander.Repo
  alias Overlander.Telemetry.Reading
  alias Overlander.Trips

  @pubsub Overlander.PubSub
  @topic "alerts"
  @no_repeat_s 30 * 60
  @backlog_s 30 * 60
  @rank %{"warning" => 1, "critical" => 2}

  @typedoc "Since when each rule's value has been past each threshold, by rule id."
  @type streaks :: %{optional(integer()) => %{optional(String.t()) => DateTime.t()}}

  @doc "Subscribes the caller to `{:alert, alert}` messages."
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  # ── Rules ──────────────────────────────────────────────────────────────

  @doc "Every rule, in a stable order (owner only)."
  @spec list_rules(Scope.t()) :: [Rule.t()]
  def list_rules(%Scope{} = scope) do
    if Scope.owner?(scope), do: Repo.all(from r in Rule, order_by: r.id), else: []
  end

  @doc "A rule by id (owner only), or nil."
  @spec get_rule(Scope.t(), integer()) :: Rule.t() | nil
  def get_rule(%Scope{} = scope, id) do
    if Scope.owner?(scope), do: Repo.get(Rule, id)
  end

  @doc "Changeset for the rule form."
  def change_rule(%Rule{} = rule, attrs \\ %{}), do: Rule.changeset(rule, attrs)

  @spec update_rule(Scope.t(), Rule.t(), map()) :: {:ok, Rule.t()} | {:error, term()}
  def update_rule(%Scope{} = scope, %Rule{} = rule, attrs) do
    with :ok <- require_owner(scope) do
      rule |> Rule.changeset(attrs) |> Repo.update()
    end
  end

  # ── Alerts ─────────────────────────────────────────────────────────────

  @doc "Open alerts with their rule, critical first, then newest (owner only)."
  @spec list_open(Scope.t()) :: [Alert.t()]
  def list_open(%Scope{} = scope) do
    if Scope.owner?(scope) do
      from(a in Alert,
        where: is_nil(a.resolved_at),
        order_by: [desc: a.severity == "critical", desc: a.last_raised_at],
        preload: :rule
      )
      |> Repo.all()
    else
      []
    end
  end

  @doc "\"I'm fine\": the alert stays open but is not raised again unless it gets worse."
  @spec acknowledge(Scope.t(), integer()) :: {:ok, Alert.t()} | {:error, term()}
  def acknowledge(%Scope{} = scope, id), do: close_or_quiet(scope, id, :acknowledged_at)

  @doc "\"Resolved\": closes the alert."
  @spec resolve(Scope.t(), integer()) :: {:ok, Alert.t()} | {:error, term()}
  def resolve(%Scope{} = scope, id), do: close_or_quiet(scope, id, :resolved_at)

  # Conditional update: a second press, or a press on an alert already
  # resolved elsewhere, changes nothing.
  defp close_or_quiet(scope, id, stamp) do
    with :ok <- require_owner(scope) do
      now = DateTime.utc_now(:second)

      from(a in Alert,
        where: a.id == ^id and is_nil(a.resolved_at) and is_nil(field(a, ^stamp)),
        select: a
      )
      |> Repo.update_all(set: [{stamp, now}, {:updated_at, now}])
      |> case do
        {1, [alert]} -> {:ok, broadcast(alert)}
        _ -> {:error, :unchanged}
      end
    end
  end

  # ── Evaluation ─────────────────────────────────────────────────────────

  @doc """
  Checks one reading against the rules of its source and raises what is due.
  Takes and returns the streaks (see `t:streaks/0`). A reading more than 30
  minutes old when it arrives (a backlog sent after a dead zone) changes
  nothing, so old trouble is not raised as new. The health board's
  freshness limits are far shorter (10 s for OBD) and would drop readings
  that are merely late.
  """
  @spec evaluate(Reading.t(), streaks(), DateTime.t()) :: streaks()
  def evaluate(%Reading{} = reading, streaks, now \\ DateTime.utc_now()) do
    if DateTime.diff(now, reading.ts) > @backlog_s do
      streaks
    else
      rules = Repo.all(from r in Rule, where: r.source == ^reading.source)
      mode = if Enum.any?(rules, &(&1.enabled and &1.mode != "any")), do: Trips.mode_at(now)
      Enum.reduce(rules, streaks, &check(&1, reading, mode, &2))
    end
  end

  defp check(rule, reading, mode, streaks) do
    value = reading.data[rule.field]

    cond do
      # Off or not for now: a streak must start over once the rule applies again.
      not rule.enabled or rule.mode not in ["any", to_string(mode)] ->
        Map.delete(streaks, rule.id)

      # A reading without this number neither starts nor breaks a streak.
      not is_number(value) ->
        streaks

      true ->
        track(rule, Rule.severity(rule, value), value, reading.ts, streaks)
    end
  end

  defp track(rule, nil, _value, _ts, streaks), do: Map.delete(streaks, rule.id)

  defp track(rule, severity, value, ts, streaks) do
    # A critical value is past the warning threshold too; a warning value
    # breaks a critical streak.
    held =
      streaks
      |> Map.get(rule.id, %{})
      |> Map.take(if severity == "critical", do: ["warning", "critical"], else: ["warning"])
      |> Map.put_new("warning", ts)
      |> Map.put_new(severity, ts)

    due =
      held
      |> Enum.filter(fn {_severity, since} -> DateTime.diff(ts, since) >= rule.min_duration_s end)
      |> Enum.max_by(fn {severity, _since} -> @rank[severity] end, fn -> nil end)

    with {due_severity, _since} <- due, do: raise_alert(rule, due_severity, value * 1.0, ts)
    Map.put(streaks, rule.id, held)
  end

  defp raise_alert(rule, severity, value, at) do
    case Repo.one(from a in Alert, where: a.rule_id == ^rule.id and is_nil(a.resolved_at)) do
      nil -> raise_new(rule, severity, value, at)
      open -> raise_open(open, severity, value, at)
    end
  end

  defp raise_open(open, severity, value, at) do
    cond do
      worse?(severity, open.severity) ->
        raise_again(open,
          severity: severity,
          value: value,
          last_raised_at: at,
          acknowledged_at: nil
        )

      open.acknowledged_at || recent?(open, at) ->
        :quiet

      # The repeat says how bad it is now, which may be better than before.
      true ->
        raise_again(open, severity: severity, value: value, last_raised_at: at)
    end
  end

  # After "Resolved", the rule's last alert still holds the 30-minute window.
  defp raise_new(rule, severity, value, at) do
    last =
      from(a in Alert, where: a.rule_id == ^rule.id, order_by: [desc: a.last_raised_at], limit: 1)
      |> Repo.one()

    if last && recent?(last, at) && not worse?(severity, last.severity) do
      :quiet
    else
      %Alert{rule_id: rule.id, severity: severity, value: value}
      |> Ecto.Changeset.change(raised_at: at, last_raised_at: at)
      |> Repo.insert!()
      |> raised()
    end
  end

  defp raise_again(alert, changes) do
    alert |> Ecto.Changeset.change(changes) |> Repo.update!() |> raised()
  end

  # The one place an alert is raised (new, repeated or worse).
  # Notifications are queued first, so pages that reload on the broadcast see them.
  defp raised(alert) do
    :ok = Notifications.alert_raised(alert)
    broadcast(alert)
  end

  defp broadcast(alert) do
    alert = Repo.preload(alert, :rule)
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:alert, alert})
    alert
  end

  defp worse?(severity, than), do: @rank[severity] > @rank[than]
  defp recent?(alert, at), do: DateTime.diff(at, alert.last_raised_at) < @no_repeat_s

  defp require_owner(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})
end
