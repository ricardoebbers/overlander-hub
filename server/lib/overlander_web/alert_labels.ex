defmodule OverlanderWeb.AlertLabels do
  @moduledoc "Translated alert names, severities and values, for the alerts page and notifications."

  use Gettext, backend: OverlanderWeb.Gettext

  def rule_name("power_station_low"), do: gettext("Power station battery low")
  def rule_name("phone_battery_low"), do: gettext("Phone battery low")
  def rule_name("starlink_latency_high"), do: gettext("Starlink slow")
  def rule_name("fuel_low"), do: gettext("Fuel low")
  def rule_name("car_battery_low"), do: gettext("Car 12 V battery low")
  def rule_name(key), do: key

  def severity("critical"), do: gettext("Critical")
  def severity(_warning), do: gettext("Warning")

  def unit("voltage_v"), do: "V"
  def unit("latency_ms"), do: "ms"
  def unit(_percent), do: "%"

  @doc "A rule's number with its unit: `12.5 V`, `15 %`."
  def number(value, field) do
    text = if value == Float.round(value), do: Integer.to_string(round(value)), else: "#{value}"
    "#{text} #{unit(field)}"
  end
end
