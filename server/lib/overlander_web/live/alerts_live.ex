defmodule OverlanderWeb.AlertsLive do
  @moduledoc """
  Owner's alerts page, a glance page (ADR 0014): open alerts first, each a
  card framed in its colour with its severity as a large
  `CoreComponents.status/1`, when it was raised, what and its value, and "I'm
  fine" and "Resolved" as finger-sized buttons (AL-03); with none, a green
  band says so. Then the rules with their thresholds, minimum duration and
  on/off (AL-01), then the latest notifications sent (#25), trip start and
  end included (#144), as plain lists; each notification with its state in
  words and its time on one line, then what, to whom, its channel and, for a
  critical alert sent on to the person's next channel, why (#88). Updates when an alert is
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
      <.header>{gettext("Alerts")}</.header>

      <%!-- The band first (ADR 0014, glance pages): with no open alert a green
        one; otherwise each open alert is one, framed in its colour, its answer
        inside it. --%>
      <section aria-labelledby="open-alerts-heading" class="space-y-4">
        <h2 id="open-alerts-heading" class="sr-only">{gettext("Open alerts")}</h2>
        <.band
          :if={@alerts == []}
          id="no-open-alerts"
          level={:green}
          title={gettext("No open alerts")}
        />
        <ul id="open-alerts" class="space-y-4">
          <li
            :for={alert <- @alerts}
            id={"alert-#{alert.id}"}
            data-severity={alert.severity}
            data-acknowledged={to_string(alert.acknowledged_at != nil)}
            class={[
              "rounded-box border-2 p-4 space-y-2",
              if(alert.severity == "critical", do: "border-error", else: "border-warning")
            ]}
          >
            <%!-- Top to bottom on a phone: status and time, then what, then the figure. --%>
            <p class="flex flex-wrap items-center gap-x-2 gap-y-1">
              <.status level={severity_level(alert.severity)} class="text-lg">
                {severity(alert.severity)}
              </.status>
              <span class="text-sm text-muted tabular-nums">
                {gettext("Raised %{ago}", ago: ago(@now, alert.raised_at))}
                <span :if={alert.last_raised_at != alert.raised_at}>
                  · {gettext("again %{ago}", ago: ago(@now, alert.last_raised_at))}
                </span>
                <span :if={alert.acknowledged_at}>· {gettext("marked as fine")}</span>
              </span>
            </p>
            <p class="text-lg font-semibold break-words">{rule_name(alert.rule.key)}</p>
            <p class="text-4xl font-semibold tabular-nums">
              {number(alert.value, alert.rule.field)}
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

      <section class="space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Rules")}</h2>
        <ul id="alert-rules" class="divide-y">
          <li
            :for={rule <- @rules}
            id={"rule-#{rule.id}"}
            data-enabled={to_string(rule.enabled)}
            class={["py-3 space-y-2", !rule.enabled && "text-muted"]}
          >
            <div class="flex flex-wrap items-center gap-2">
              <%!-- Wide enough to read on a phone: the rest drops under it. --%>
              <span class="font-medium flex-1 min-w-[min(16rem,100%)]">{rule_name(rule.key)}</span>
              <.status :if={!rule.enabled} level={:grey}>{gettext("Off")}</.status>
              <.tag>{mode(rule.mode)}</.tag>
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
            <p>{condition(rule)}</p>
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

      <section class="space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Notifications sent")}</h2>
        <p :if={@deliveries == []} id="no-deliveries" class="text-muted">
          {gettext("No notifications yet.")}
        </p>
        <ul id="deliveries" class="divide-y">
          <%!-- Top to bottom on a phone: status and time on one line, the text under them. --%>
          <li
            :for={delivery <- @deliveries}
            id={"delivery-#{delivery.id}"}
            data-status={delivery.status}
            class="py-2 space-y-1"
          >
            <p class="flex flex-wrap items-center gap-x-2 gap-y-1">
              <.status level={delivery_level(delivery.status)}>
                {delivery_word(delivery.status)}
              </.status>
              <span class="text-sm text-muted tabular-nums">
                {ago(@now, delivery.sent_at || delivery.inserted_at)}
              </span>
            </p>
            <p class="break-words">
              {about(delivery)} → {delivery.user.name}<span :if={delivery.channel}> · {Channel.kind_name(
                delivery.channel.kind
              )}</span>
            </p>
            <p :if={delivery.escalation} data-escalation={delivery.escalation}>
              <.icon name="hero-arrow-turn-down-right-mini" class="size-4" />
              {escalation(delivery.escalation)}
            </p>
            <p :if={delivery.error} class="break-words text-error">{delivery.error}</p>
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
