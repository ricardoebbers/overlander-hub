defmodule Overlander.Notifications.Settings do
  @moduledoc """
  A person's notification preferences: which kinds of alert they want (alerts
  reach the owner only), whether they want to hear when a trip starts and
  ends (#144), and quiet hours in their time zone. Critical alerts arrive
  during quiet hours too; warnings and trip messages wait until the quiet
  hours end. A person without a row gets the defaults: every alert, no trip
  messages, no quiet hours.

  `escalate_after_min` (#88): how long a critical alert may go unanswered on
  `/alerts` before it is also sent to the person's next channel; 0 never
  sends it on for that (a channel that does not deliver still falls back).
  Only the owner gets alerts, so only the owner's value is used.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "notification_settings" do
    field :alert_critical, :boolean, default: true
    field :alert_warning, :boolean, default: true
    field :trip_start_end, :boolean, default: false
    field :quiet_from, :time
    field :quiet_until, :time
    field :time_zone, :string, default: "America/Sao_Paulo"
    field :escalate_after_min, Overlander.Minutes, default: 10

    belongs_to :user, Overlander.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(settings, attrs) do
    settings
    |> cast(attrs, [
      :alert_critical,
      :alert_warning,
      :trip_start_end,
      :quiet_from,
      :quiet_until,
      :time_zone,
      :escalate_after_min
    ])
    |> update_change(:time_zone, &String.trim/1)
    |> validate_required([:time_zone, :escalate_after_min])
    # Up to a day: longer is "never" in practice.
    |> validate_number(:escalate_after_min,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 24 * 60
    )
    |> validate_change(:time_zone, fn :time_zone, zone ->
      if match?({:ok, _}, DateTime.now(zone)),
        do: [],
        else: [time_zone: dgettext_noop("errors", "is not a known IANA time zone")]
    end)
    |> validate_quiet_hours()
  end

  defp validate_quiet_hours(changeset) do
    case {get_field(changeset, :quiet_from), get_field(changeset, :quiet_until)} do
      {nil, nil} ->
        changeset

      {from, until} when from == until or is_nil(from) or is_nil(until) ->
        add_error(
          changeset,
          :quiet_until,
          dgettext_noop("errors", "give both times, and different ones")
        )

      _ ->
        changeset
    end
  end

  @doc "Whether the person wants alerts of this severity."
  @spec wants?(t(), String.t()) :: boolean()
  def wants?(%__MODULE__{alert_critical: on}, "critical"), do: on
  def wants?(%__MODULE__{alert_warning: on}, "warning"), do: on

  @doc """
  When the quiet hours around `now` end, in UTC, or nil outside quiet hours.
  `quiet_from` is included, `quiet_until` is not; a range like 22:00-07:00
  runs over midnight.
  """
  @spec quiet_until(t(), DateTime.t()) :: DateTime.t() | nil
  def quiet_until(%__MODULE__{quiet_from: nil}, _now), do: nil
  def quiet_until(%__MODULE__{quiet_until: nil}, _now), do: nil

  def quiet_until(%__MODULE__{quiet_from: from, quiet_until: until} = settings, now) do
    local = DateTime.shift_zone!(now, settings.time_zone)
    date = DateTime.to_date(local)
    time = DateTime.to_time(local)
    after_from? = Time.compare(time, from) != :lt
    before_until? = Time.compare(time, until) == :lt

    cond do
      Time.compare(from, until) == :lt and after_from? and before_until? ->
        at(date, until, settings)

      Time.compare(from, until) == :lt ->
        nil

      before_until? ->
        at(date, until, settings)

      after_from? ->
        at(Date.add(date, 1), until, settings)

      true ->
        nil
    end
  end

  # A local time skipped by a DST change resolves to the first valid instant
  # after it; a repeated one to the first (as Trip.departs_at/1 does).
  defp at(date, time, settings) do
    case DateTime.new(date, time, settings.time_zone) do
      {:ok, dt} -> dt
      {:gap, _before, just_after} -> just_after
      {:ambiguous, first, _second} -> first
    end
    |> DateTime.shift_zone!("Etc/UTC")
  end
end
