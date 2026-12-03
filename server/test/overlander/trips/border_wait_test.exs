defmodule Overlander.Trips.BorderWaitTest do
  @moduledoc """
  The expected wait at a border day (#121): the provisional rule, with fixed
  dates, made-up countries ("País A", "País B") and made-up holidays only.
  March 2030 starts on a Friday: Fri 1, Mon 4, Fri 8, Mon 11, Fri 15.
  """
  use ExUnit.Case, async: true

  alias Overlander.Trips.{BorderWait, Day, Holiday, Trip}

  @both ["País A", "País B"]

  defp public(country, name, from, to \\ nil),
    do: %Holiday{country: country, kind: "public", name: name, starts_on: from, ends_on: to}

  defp school(country, name, from, to),
    do: %Holiday{country: country, kind: "school", name: name, starts_on: from, ends_on: to}

  defp estimate(holidays, date, countries \\ @both),
    do: BorderWait.estimate(BorderWait.calendar(holidays), date, countries)

  describe "estimate/3" do
    test "a quiet weekday is a short wait, with no reasons" do
      assert %{level: :short, reasons: []} = estimate([], ~D[2030-03-12])
      assert %{level: :short, reasons: []} = estimate([], ~D[2030-03-09])
    end

    test "a Friday, Sunday or Monday is medium" do
      assert %{level: :medium, reasons: [{:weekday, 5}]} = estimate([], ~D[2030-03-08])
      assert %{level: :medium, reasons: [{:weekday, 7}]} = estimate([], ~D[2030-03-10])
      assert %{level: :medium, reasons: [{:weekday, 1}]} = estimate([], ~D[2030-03-11])
    end

    test "a public holiday in either country is long, the days around it medium" do
      holidays = [public("País B", "Feriado Teste", ~D[2030-03-13])]

      assert %{level: :long, reasons: [{:holiday, "País B", "Feriado Teste"}]} =
               estimate(holidays, ~D[2030-03-13])

      assert %{level: :medium, reasons: [{:day_before, "País B", "Feriado Teste"}]} =
               estimate(holidays, ~D[2030-03-12])

      assert %{level: :medium, reasons: [{:day_after, "País B", "Feriado Teste"}]} =
               estimate(holidays, ~D[2030-03-14])

      # Only the countries the day names count.
      assert %{level: :short, reasons: []} = estimate(holidays, ~D[2030-03-13], ["País A"])
      assert %{level: :short} = estimate(holidays, ~D[2030-03-13], [])
      # The same text: another spelling is another country.
      assert %{level: :short} = estimate(holidays, ~D[2030-03-13], ["Pais B"])
    end

    test "a holiday next to a weekend makes a long weekend: its weekend days are long" do
      holidays = [public("País A", "Feriado Teste", ~D[2030-03-11])]

      assert %{level: :long, reasons: [{:long_weekend, "País A", "Feriado Teste"}]} =
               estimate(holidays, ~D[2030-03-09])

      assert %{level: :long, reasons: reasons} = estimate(holidays, ~D[2030-03-10])
      assert {:weekday, 7} in reasons
      assert {:long_weekend, "País A", "Feriado Teste"} in reasons
      assert {:day_before, "País A", "Feriado Teste"} in reasons

      # The Friday before is no day off; the Tuesday after is the day after.
      assert %{level: :medium, reasons: [{:weekday, 5}]} = estimate(holidays, ~D[2030-03-08])

      assert %{level: :medium, reasons: [{:day_after, "País A", "Feriado Teste"}]} =
               estimate(holidays, ~D[2030-03-12])
    end

    test "a holiday apart from the weekend makes no long weekend" do
      holidays = [public("País A", "Feriado Teste", ~D[2030-03-06])]
      assert %{level: :short, reasons: []} = estimate(holidays, ~D[2030-03-09])
    end

    test "a holiday of several days counts each of them" do
      holidays = [public("País B", "Carnaval Teste", ~D[2030-03-04], ~D[2030-03-05])]

      assert %{level: :long, reasons: [{:holiday, "País B", "Carnaval Teste"}]} =
               estimate(holidays, ~D[2030-03-05])

      # Sat 2 to Tue 5 are four days off in a row.
      assert %{level: :long} = estimate(holidays, ~D[2030-03-02])
      assert %{level: :medium} = estimate(holidays, ~D[2030-03-06])
    end

    test "school holidays raise the wait one step, never past long" do
      holidays = [school("País B", "Férias Teste", ~D[2030-03-01], ~D[2030-03-31])]

      assert %{level: :medium, reasons: [{:school, "País B", "Férias Teste"}]} =
               estimate(holidays, ~D[2030-03-12])

      assert %{level: :long, reasons: [{:weekday, 5}, {:school, "País B", "Férias Teste"}]} =
               estimate(holidays, ~D[2030-03-08])

      holidays = [public("País A", "Feriado Teste", ~D[2030-03-13]) | holidays]
      assert %{level: :long} = estimate(holidays, ~D[2030-03-13])

      # Outside the period, nothing.
      assert %{level: :short} = estimate(holidays, ~D[2030-04-02])
    end
  end

  defp trip(departure, holidays \\ [], border \\ [{2, "País A", "País B"}]) do
    days =
      for position <- 1..4 do
        case List.keyfind(border, position, 0) do
          {^position, from, to} ->
            %Day{
              id: position,
              position: position,
              is_border_day: true,
              leaving_country: from,
              entering_country: to
            }

          nil ->
            %Day{id: position, position: position}
        end
      end

    %Trip{departure_date: departure, days: days, holidays: holidays, time_zone: "Etc/UTC"}
  end

  describe "days/1" do
    test "estimates each border day on its date, and follows the departure" do
      holidays = [public("País B", "Feriado Teste", ~D[2030-03-13])]

      assert %{2 => %{date: ~D[2030-03-13], level: :long, countries: @both}} =
               BorderWait.days(trip(~D[2030-03-12], holidays))

      assert %{2 => %{date: ~D[2030-03-14], level: :medium}} =
               BorderWait.days(trip(~D[2030-03-13], holidays))

      assert BorderWait.days(trip(nil, holidays)) == %{}
    end
  end

  describe "suggestions/2" do
    test "the nearest departures earlier and later whose border days are all short" do
      # Fri 1 and Sun 3: both medium now.
      trip = trip(~D[2030-03-01], [], [{1, "País A", "País B"}, {3, "País B", "País A"}])

      assert %{quiet: false, earlier: earlier, later: later} =
               BorderWait.suggestions(trip, ~D[2030-01-01])

      # Thu 28 Feb puts them on Thu and Sat.
      assert %{departure: ~D[2030-02-28], shift: -1, days: [day1, day3]} = earlier

      assert day1 == %{
               position: 1,
               from: ~D[2030-03-01],
               from_level: :medium,
               to: ~D[2030-02-28],
               to_level: :short
             }

      assert %{position: 3, from: ~D[2030-03-03], to: ~D[2030-03-02], to_level: :short} = day3

      # Sat 2 and Mon 4 moves only one off; Tue 5 puts them on Tue and Thu.
      assert %{departure: ~D[2030-03-05], shift: 4} = later
    end

    test "never before today" do
      trip = trip(~D[2030-03-01], [], [{1, "País A", "País B"}, {3, "País B", "País A"}])
      assert %{earlier: nil, later: %{shift: 4}} = BorderWait.suggestions(trip, ~D[2030-03-01])

      # A departure already past: a later date before today is no suggestion either.
      assert %{earlier: nil, later: %{departure: ~D[2030-03-12]}} =
               BorderWait.suggestions(trip, ~D[2030-03-08])
    end

    test "the best reachable when no date is all short" do
      holidays = [school("País B", "Férias Teste", ~D[2030-01-01], ~D[2030-06-30])]
      # Day 2 on Fri 8: long. Thu 7 is the nearest medium.
      trip = trip(~D[2030-03-07], holidays)

      assert %{earlier: %{departure: ~D[2030-03-06], days: [%{to_level: :medium}]}} =
               BorderWait.suggestions(trip, ~D[2030-01-01])

      assert %{later: %{departure: ~D[2030-03-08], days: [%{to: ~D[2030-03-09]}]}} =
               BorderWait.suggestions(trip, ~D[2030-01-01])
    end

    test "nothing to suggest when every border day is short, or nothing is quieter" do
      assert %{quiet: true, earlier: nil, later: nil} =
               BorderWait.suggestions(trip(~D[2030-03-11]), ~D[2030-01-01])

      holidays = [school("País A", "Férias Teste", ~D[2029-12-01], ~D[2030-06-30])]
      # Every day is at least medium; Tue 12 already is no worse than any other.
      assert %{quiet: false, earlier: nil, later: nil} =
               BorderWait.suggestions(trip(~D[2030-03-11], holidays), ~D[2030-01-01])
    end

    test "nil without a departure date or border days" do
      assert BorderWait.suggestions(trip(nil), ~D[2030-01-01]) == nil
      assert BorderWait.suggestions(trip(~D[2030-03-11], [], []), ~D[2030-01-01]) == nil
    end
  end
end
