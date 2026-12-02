defmodule Overlander.Alerts.Rule do
  @moduledoc """
  One alert rule (AL-01): a number in a source's readings (`field` of `data`)
  that is bad when it goes `below` or `above` `warning_at`, and worse past
  `critical_at`. It must stay bad for `min_duration_s` before an alert is
  raised. `mode` says when the rule applies: on the road, parked, or any time
  (AL-04, following the day plan).

  The rules come with the migration; the owner tunes thresholds, duration and
  on/off. Which number a rule watches is fixed.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "alert_rules" do
    field :key, :string
    field :source, :string
    field :field, :string
    field :comparison, :string
    field :warning_at, :float
    field :critical_at, :float
    field :min_duration_s, :integer
    field :mode, :string
    field :enabled, :boolean, default: true

    timestamps(type: :utc_datetime)
  end

  @doc "Thresholds, duration and on/off, as the owner tunes them."
  def changeset(rule, attrs) do
    rule
    |> cast(attrs, [:warning_at, :critical_at, :min_duration_s, :enabled])
    |> validate_required([:warning_at, :min_duration_s])
    |> validate_number(:min_duration_s,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 86_400
    )
    |> validate_critical_past_warning()
  end

  @doc ~s|"critical", "warning" or nil for a value under this rule.|
  @spec severity(t(), number()) :: String.t() | nil
  def severity(%__MODULE__{} = rule, value) do
    cond do
      rule.critical_at != nil and beyond?(rule.comparison, value, rule.critical_at) -> "critical"
      beyond?(rule.comparison, value, rule.warning_at) -> "warning"
      true -> nil
    end
  end

  defp beyond?("below", value, threshold), do: value < threshold
  defp beyond?("above", value, threshold), do: value > threshold

  defp validate_critical_past_warning(changeset) do
    comparison = get_field(changeset, :comparison)
    warning_at = get_field(changeset, :warning_at)
    critical_at = get_field(changeset, :critical_at)

    if warning_at && critical_at && !beyond?(comparison, critical_at, warning_at) do
      message =
        if comparison == "below",
          do: dgettext_noop("errors", "must be lower than the warning threshold"),
          else: dgettext_noop("errors", "must be higher than the warning threshold")

      add_error(changeset, :critical_at, message)
    else
      changeset
    end
  end
end
