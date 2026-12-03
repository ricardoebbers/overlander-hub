defmodule OverlanderWeb.AlertsLive do
  @moduledoc """
  Owner's alerts page: open alerts first, each a framed card with its
  severity as a `CoreComponents.status/1` and "I'm fine" and "Resolved" as
  finger-sized buttons (AL-03), then the rules with their thresholds, minimum
  duration and on/off (AL-01), then the latest notifications sent (#25), trip
  start and end included (#144), as plain lists; each notification with its
  channel, its state in words and, for a critical alert sent on to the
  person's next channel, why (#88). Updates when an alert is
  raised or answered, and re-ages every 30 s.
  """
  use OverlanderWeb, :live_view

  import OverlanderWeb.AlertLabels

  alias Overlander.Alerts
  alias Overlander.Alerts.Rule
  alias Overlander.Notifications
  alias Overlander.Notifications.Channel

  @reage_every_ms 30_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Alerts.subscribe()
      :timer.send_interval(@reage_every_ms, :reage)
    end

    {:ok,
     socket
     |> assign(page_title: gettext("Alerts"), editing: nil, rule_form: nil)
     |> load()}
  end

  @impl true
  def handle_info({:alert, _alert}, socket), do: {:noreply, load(socket)}
  def handle_info(:reage, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event(action, %{"id" => id}, socket) when action in ["fine", "resolve"] do
    scope = socket.assigns.current_scope

    case Integer.parse(id) do
      {id, ""} when action == "fine" -> Alerts.acknowledge(scope, id)
      {id, ""} -> Alerts.resolve(scope, id)
      _ -> :ignore
    end

    {:noreply, load(socket)}
  end

  def handle_event("edit_rule", %{"id" => id}, socket) do
    case parse_rule(socket, id) do
      nil ->
        {:noreply, load(socket)}

      rule ->
        {:noreply, assign(socket, editing: rule, rule_form: to_form(Alerts.change_rule(rule)))}
    end
  end

  def handle_event("save_rule", _params, %{assigns: %{editing: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("save_rule", %{"rule" => params}, socket) do
    %{current_scope: scope, editing: rule} = socket.assigns

    case Alerts.update_rule(scope, rule, params) do
      {:ok, _} -> {:noreply, socket |> assign(editing: nil, rule_form: nil) |> load()}
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, rule_form: to_form(cs))}
      {:error, _} -> {:noreply, socket |> assign(editing: nil, rule_form: nil) |> load()}
    end
  end

  def handle_event("cancel", _, socket),
    do: {:noreply, assign(socket, editing: nil, rule_form: nil)}

  defp parse_rule(socket, id) do
    case Integer.parse(id) do
      {id, ""} -> Alerts.get_rule(socket.assigns.current_scope, id)
      _ -> nil
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      alerts: Alerts.list_open(scope),
      rules: Alerts.list_rules(scope),
      deliveries: Notifications.list_deliveries(scope),
      now: DateTime.utc_now()
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">{gettext("Alerts")}</h1>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Open alerts")}</h2>
        <p :if={@alerts == []} id="no-open-alerts" class="text-base-content/70">
          {gettext("No open alerts.")}
        </p>
        <ul id="open-alerts" class="space-y-2">
          <li
            :for={alert <- @alerts}
            id={"alert-#{alert.id}"}
            data-severity={alert.severity}
            data-acknowledged={to_string(alert.acknowledged_at != nil)}
            class={[
              "rounded-box border-2 p-4 space-y-3",
              if(alert.severity == "critical", do: "border-error", else: "border-warning")
            ]}
          >
            <div class="flex flex-wrap items-center gap-2">
              <.status level={severity_level(alert.severity)} class="text-base">
                {severity(alert.severity)}
              </.status>
              <span class="font-semibold flex-1">{rule_name(alert.rule.key)}</span>
              <span class="text-xl font-semibold tabular-nums">
                {number(alert.value, alert.rule.field)}
              </span>
            </div>
            <p class="text-sm text-base-content/70">
              {gettext("Raised %{ago}", ago: ago(@now, alert.raised_at))}
              <span :if={alert.last_raised_at != alert.raised_at}>
                · {gettext("again %{ago}", ago: ago(@now, alert.last_raised_at))}
              </span>
              <span :if={alert.acknowledged_at}>· {gettext("marked as fine")}</span>
            </p>
            <%!-- One under the other and full width on a phone: hit from a moving car. --%>
            <div class="grid gap-2 sm:flex">
              <button
                :if={!alert.acknowledged_at}
                id={"fine-#{alert.id}"}
                phx-click="fine"
                phx-value-id={alert.id}
                class="btn btn-outline"
              >
                {gettext("I'm fine")}
              </button>
              <button
                id={"resolve-#{alert.id}"}
                phx-click="resolve"
                phx-value-id={alert.id}
                class="btn btn-primary"
              >
                {gettext("Resolved")}
              </button>
            </div>
          </li>
        </ul>
      </section>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Rules")}</h2>
        <ul id="alert-rules" class="divide-y">
          <li
            :for={rule <- @rules}
            id={"rule-#{rule.id}"}
            data-enabled={to_string(rule.enabled)}
            class={["py-3 space-y-2", !rule.enabled && "text-base-content/70"]}
          >
            <div class="flex flex-wrap items-center gap-2">
              <span class="font-medium flex-1">{rule_name(rule.key)}</span>
              <span :if={!rule.enabled} class="badge badge-sm badge-ghost">{gettext("Off")}</span>
              <span class="badge badge-sm">{mode(rule.mode)}</span>
              <button
                :if={@editing == nil or @editing.id != rule.id}
                id={"edit-rule-#{rule.id}"}
                phx-click="edit_rule"
                phx-value-id={rule.id}
                class="btn btn-ghost btn-sm"
              >
                {gettext("Edit")}
              </button>
            </div>
            <p class="text-sm">{condition(rule)}</p>
            <.form
              :if={@editing && @editing.id == rule.id}
              for={@rule_form}
              id={"rule-form-#{rule.id}"}
              phx-submit="save_rule"
              class="space-y-2"
            >
              <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
                <.input
                  field={@rule_form[:warning_at]}
                  type="number"
                  step="any"
                  label={gettext("Warning at (%{unit})", unit: unit(rule.field))}
                  required
                />
                <.input
                  field={@rule_form[:critical_at]}
                  type="number"
                  step="any"
                  label={gettext("Critical at (%{unit})", unit: unit(rule.field))}
                />
                <.input
                  field={@rule_form[:min_duration_s]}
                  type="number"
                  min="0"
                  label={gettext("For at least (seconds)")}
                  required
                />
              </div>
              <.input field={@rule_form[:enabled]} type="checkbox" label={gettext("On")} />
              <div class="flex gap-2">
                <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
                <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">
                  {gettext("Cancel")}
                </button>
              </div>
            </.form>
          </li>
        </ul>
      </section>

      <section class="space-y-2">
        <h2 class="text-lg font-semibold">{gettext("Notifications sent")}</h2>
        <p :if={@deliveries == []} id="no-deliveries" class="text-base-content/70">
          {gettext("No notifications yet.")}
        </p>
        <ul id="deliveries" class="divide-y text-sm">
          <li
            :for={delivery <- @deliveries}
            id={"delivery-#{delivery.id}"}
            data-status={delivery.status}
            class="flex flex-wrap items-center gap-2 py-2"
          >
            <.status level={delivery_level(delivery.status)}>
              {delivery_word(delivery.status)}
            </.status>
            <span class="flex-1">
              {about(delivery)} → {delivery.user.name}<span :if={delivery.channel}> · {Channel.kind_name(
                delivery.channel.kind
              )}</span>
            </span>
            <span class="text-base-content/70">
              {ago(@now, delivery.sent_at || delivery.inserted_at)}
            </span>
            <span
              :if={delivery.escalation}
              data-escalation={delivery.escalation}
              class="w-full text-base-content/70"
            >
              <.icon name="hero-arrow-turn-down-right-mini" class="size-4" />
              {escalation(delivery.escalation)}
            </span>
            <span :if={delivery.error} class="w-full text-error">{delivery.error}</span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  defp about(%{kind: "alert"} = delivery),
    do: "#{rule_name(delivery.alert.rule.key)} · #{severity(delivery.severity)}"

  defp about(%{kind: "trip_started", trip: trip}), do: "#{trip.name} · #{gettext("Trip started")}"
  defp about(%{kind: "trip_finished", trip: trip}), do: "#{trip.name} · #{gettext("Trip ended")}"

  defp delivery_word("sent"), do: gettext("Sent")
  defp delivery_word("refused"), do: gettext("Refused")
  defp delivery_word("failed"), do: gettext("Gave up")
  defp delivery_word("cancelled"), do: gettext("Not sent")
  defp delivery_word(_queued), do: gettext("Queued")

  defp escalation("undelivered"),
    do: gettext("Sent on: the channel before did not deliver it")

  defp escalation(_unanswered), do: gettext("Sent on: not answered in time")

  defp severity_level("critical"), do: :red
  defp severity_level(_warning), do: :yellow

  # Queued is waiting (a clock), not wrong; "not sent" was cancelled on purpose.
  defp delivery_level("sent"), do: :green
  defp delivery_level(status) when status in ["refused", "failed"], do: :red
  defp delivery_level("cancelled"), do: :grey
  defp delivery_level(_queued), do: :yellow

  defp mode("road"), do: gettext("On the road")
  defp mode("parked"), do: gettext("Parked")
  defp mode(_any), do: gettext("Always")

  @doc false
  def condition(%Rule{} = rule) do
    bindings = [
      warning: number(rule.warning_at, rule.field),
      critical: rule.critical_at && number(rule.critical_at, rule.field),
      duration: duration(rule.min_duration_s)
    ]

    case {rule.comparison, rule.critical_at} do
      {"below", nil} ->
        gettext("Below %{warning} for %{duration}", bindings)

      {"below", _} ->
        gettext("Below %{warning} (critical below %{critical}) for %{duration}", bindings)

      {"above", nil} ->
        gettext("Above %{warning} for %{duration}", bindings)

      {"above", _} ->
        gettext("Above %{warning} (critical above %{critical}) for %{duration}", bindings)
    end
  end

  defp duration(seconds) when seconds > 0 and rem(seconds, 60) == 0,
    do: gettext("%{n} min", n: div(seconds, 60))

  defp duration(seconds), do: gettext("%{n} s", n: seconds)

  defp ago(now, at) do
    case max(DateTime.diff(now, at), 0) do
      secs when secs < 60 -> gettext("%{n} s ago", n: secs)
      secs when secs < 3600 -> gettext("%{n} min ago", n: div(secs, 60))
      secs -> gettext("%{n} h ago", n: div(secs, 3600))
    end
  end
end
