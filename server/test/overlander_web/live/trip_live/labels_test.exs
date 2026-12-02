defmodule OverlanderWeb.TripLive.LabelsTest do
  use ExUnit.Case, async: false

  alias Overlander.Trips.Trip
  alias OverlanderWeb.TripLive.Labels

  @trip %Trip{departure_date: ~D[2026-05-10], departure_time: ~T[07:30:00], time_zone: "Etc/UTC"}

  setup do
    on_exit(fn -> Gettext.put_locale(OverlanderWeb.Gettext, "pt_BR") end)
  end

  test "dates and weekdays follow the locale" do
    expected = [
      {"pt_BR", "Dia 2 · seg 11/05", "Saída: 10/05/2026 07:30 (Etc/UTC)"},
      {"es", "Día 2 · lun 11/05", "Salida: 10/05/2026 07:30 (Etc/UTC)"},
      {"en", "Day 2 · Mon 05/11", "Departure: 05/10/2026 07:30 (Etc/UTC)"}
    ]

    for {locale, heading, departure} <- expected do
      Gettext.put_locale(OverlanderWeb.Gettext, locale)
      assert Labels.day_heading(@trip, 2) == heading
      assert Labels.departure(@trip) == departure
    end
  end
end
