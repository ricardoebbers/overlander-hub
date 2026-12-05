defmodule Overlander.Trips.DaySplitTest do
  # The split itself, a pure function (#119): made-up places on a grid in open
  # ocean, roads given as hours, fixed dates in UTC.
  use ExUnit.Case, async: true

  alias Overlander.Trips.{Daylight, DaySplit, SplitLimits}

  @date ~D[2030-03-20]
  @hour 3600

  # Places 0.01° apart along a parallel, so every one sees the same sun
  # within seconds; `hours` is the road time to each from the one before.
  defp places(hours, opts \\ []) do
    must = Keyword.get(opts, :must, [])
    stays = Keyword.get(opts, :stays, :all)

    for {drive, i} <- Enum.with_index([nil | hours]) do
      %{
        lat: -30.0,
        lon: -20.0 - i * 0.01,
        must_stop: i in must,
        stay: stays == :all or i in stays,
        drive: drive && {round(drive * 100_000), round(drive * @hour)}
      }
    end
  end

  defp slots(count),
    do:
      for(
        n <- 0..(count - 1)//1,
        do: %{date: Date.add(@date, n), from_zone: "Etc/UTC", to_zone: "Etc/UTC"}
      )

  defp limits(attrs \\ []) do
    struct(
      %SplitLimits{
        max_drive_minutes: 300,
        break_minutes: 0,
        daylight_minutes: 60,
        start: "time",
        start_time: ~T[08:00:00]
      },
      attrs
    )
  end

  defp propose(places, limits), do: DaySplit.propose(places, limits, slots(length(places) - 1))

  defp route({:ok, days}), do: Enum.map(days, &{&1.from, &1.to})

  test "the fewest days within the driving limit, each with its times and daylight" do
    assert {:ok, [first, second] = days} = propose(places([2, 2, 2, 2]), limits())
    assert route({:ok, days}) == [{0, 2}, {2, 4}]

    assert first.seconds == 4 * @hour
    assert first.metres == 400_000
    assert first.start == ~U[2030-03-20 08:00:00Z]
    assert first.arrival == ~U[2030-03-20 12:00:00Z]
    {_rise, sunset} = Daylight.sun(@date, -30.0, -20.02).sun
    assert first.sunset == sunset
    assert first.margin == DateTime.diff(sunset, first.arrival)
    # The second day is the next date.
    assert second.start == ~U[2030-03-21 08:00:00Z]
  end

  test "the daily break counts towards the arrival, not the driving limit" do
    {:ok, [day | _]} = propose(places([2, 2, 2, 2]), limits(break_minutes: 45))
    assert day.seconds == 4 * @hour
    assert day.arrival == ~U[2030-03-20 12:45:00Z]
  end

  test "a day is at least a minute on the road, so its driving ends after it starts" do
    {:ok, [day]} = propose(places([0]), limits())
    assert day.arrival == ~U[2030-03-20 08:01:00Z]
  end

  test "a place that must be an overnight stop is one, even when that takes a day more" do
    assert route(propose(places([1, 1, 1, 1]), limits())) == [{0, 4}]
    assert route(propose(places([1, 1, 1, 1], must: [1]), limits())) == [{0, 1}, {1, 4}]
  end

  test "a day that passes a place off the road does not drive its detour (#210)" do
    # Half an hour into place 1 and back, counted in its road and the next's.
    [a, b, c, d] = places([2.25, 2.25, 2])
    off_road = Map.put(b, :detour, {50_000, div(@hour, 2)})

    # Passing it, the day is 6 h of road, within 6 h 10; with it, 6 h 30.
    {:ok, [day]} = propose([a, off_road, c, d], limits(max_drive_minutes: 370))
    assert {day.from, day.to, day.seconds, day.metres} == {0, 3, 6 * @hour, 600_000}
    assert route(propose([a, b, c, d], limits(max_drive_minutes: 370))) == [{0, 1}, {1, 3}]
  end

  test "among the splits with the fewest days, the one whose smallest daylight margin is largest" do
    # 0 → 1 → 3 arrives at 10:00 and 12:00; 0 → 2 → 3 at 13:00 and 09:00.
    assert route(propose(places([2, 3, 1]), limits())) == [{0, 1}, {1, 3}]
  end

  test "then the one whose margins spread least" do
    # Day 1 is the same (arrives at 12:00, the smallest margin) either way;
    # then 09:30 and 11:00 rather than 11:30 and 09:00.
    assert route(propose(places([4, 1.5, 2, 1], must: [1]), limits(max_drive_minutes: 240))) ==
             [{0, 1}, {1, 2}, {2, 4}]
  end

  test "is the same split every time" do
    input = places([2, 1, 1, 2, 1, 3, 1])
    assert propose(input, limits()) == propose(input, limits())
  end

  test "starts at sunrise or dawn at the day's first place, on that day's date" do
    {:ok, [day | _]} = propose(places([1, 1]), limits(start: "sunrise"))
    {sunrise, _} = Daylight.sun(@date, -30.0, -20.0).sun
    assert day.start == sunrise

    {:ok, [day | _]} = propose(places([1, 1]), limits(start: "dawn"))
    {dawn, _} = Daylight.sun(@date, -30.0, -20.0).light
    assert day.start == dawn
    assert DateTime.compare(dawn, sunrise) == :lt
  end

  test "only places with a stay nearby, when the owner asks, but the last place is the end" do
    hours = [2, 2, 2]
    assert route(propose(places(hours, stays: []), limits())) == [{0, 2}, {2, 3}]

    assert route(propose(places(hours, stays: [1]), limits(stay_nearby: true))) ==
             [{0, 1}, {1, 3}]

    assert {:error, {:no_fit, 0, 1, 1, [:no_stay]}} =
             propose(places(hours, stays: []), limits(stay_nearby: true))
  end

  test "no split fits: the stretch and the limit it breaks" do
    # Six hours of road where five is the most.
    assert {:error, {:no_fit, 1, 2, 2, [{:drive, seconds}]}} =
             propose(places([2, 6, 1]), limits())

    assert seconds == 6 * @hour

    # Leaving at 16:00, three hours arrive at 19:00, too close to sunset.
    assert {:error, {:no_fit, 0, 1, 1, [{:daylight, margin}]}} =
             propose(places([3, 1]), limits(start_time: ~T[16:00:00]))

    assert margin < 60 * 60

    # Leaving at 22:00 runs into the next day, in the dark.
    assert {:error, {:no_fit, 0, 1, 1, reasons}} =
             propose(places([3]), limits(start_time: ~T[22:00:00]))

    assert :past_midnight in reasons
    assert Enum.any?(reasons, &match?({:daylight, _}, &1))
  end

  test "waits for every stretch's road, and says which are missing" do
    [a, b, c] = places([2, 2])

    assert {:error, {:missing, [{2, :unknown}]}} =
             propose([a, b, %{c | drive: :unknown}], limits())

    assert {:error, {:missing, [{1, :no_road}, {2, :unknown}]}} =
             propose([a, %{b | drive: :no_road}, %{c | drive: :unknown}], limits())
  end

  test "needs two places" do
    assert {:error, :too_few} = propose(places([]), limits())
  end
end
