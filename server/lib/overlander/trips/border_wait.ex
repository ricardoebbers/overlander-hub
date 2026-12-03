defmodule Overlander.Trips.BorderWait do
  @moduledoc """
  The expected wait at a border day's crossing (#121, ADR 0024), worked out
  from its date and the trip's holiday calendar (`Trips.Holiday`) for the
  countries the day names. Pure: the same trip and dates give the same
  answer, and nothing here changes the trip.

  The rule (provisional, for the owner to confirm):

    * a border day starts as a `:short` wait;
    * a Friday, Sunday or Monday, or the day before or after a public holiday
      in either country, makes it `:medium`;
    * a public holiday in either country, or a long weekend around one (three
      days off or more in a row, weekends and that country's public holidays,
      with at least one holiday), makes it `:long`;
    * school holidays in either country raise it one step, up to `:long`.

  Each estimate carries the reasons that led to it. `suggestions/2` looks for
  the nearest departures, up to 30 days earlier and later, whose border days
  are quieter.
  """

  alias Overlander.Trips.{Day, Holiday, Trip}

  @type level :: :short | :medium | :long
  @type reason ::
          {:weekday, 1..7}
          | {:holiday | :long_weekend | :day_before | :day_after | :school, String.t(),
             String.t()}
  @type estimate :: %{level: level(), reasons: [reason()], countries: [String.t()]}
  @type calendar :: %{
          public: %{String.t() => %{Date.t() => String.t()}},
          school: [Holiday.t()]
        }
  @type move :: %{
          position: pos_integer(),
          from: Date.t(),
          from_level: level(),
          to: Date.t(),
          to_level: level()
        }
  @type suggestion :: %{departure: Date.t(), shift: integer(), days: [move()]}

  @levels [:short, :medium, :long]
  @busy_weekdays [5, 7, 1]
  @search_days 30

  def levels, do: @levels
  def search_days, do: @search_days

  @doc """
  The trip's holidays, ready to look dates up: each country's public holiday
  dates (an entry of several days gives each of them) and its school periods.
  """
  @spec calendar([Holiday.t()]) :: calendar()
  def calendar(holidays) do
    {public, school} = Enum.split_with(holidays, &(&1.kind == "public"))

    public =
      Enum.reduce(public, %{}, fn holiday, acc ->
        dates =
          Map.new(Date.range(holiday.starts_on, Holiday.last_day(holiday)), &{&1, holiday.name})

        # The earlier entry keeps its name where two overlap.
        Map.update(acc, holiday.country, dates, &Map.merge(dates, &1))
      end)

    %{public: public, school: school}
  end

  @doc "The countries a border day names, left and entered, each once."
  @spec countries(Day.t()) :: [String.t()]
  def countries(%Day{leaving_country: from, entering_country: to}),
    do: Enum.uniq(for country <- [from, to], country not in [nil, ""], do: country)

  @doc "The expected wait on `date` at a border between `countries`."
  @spec estimate(calendar(), Date.t(), [String.t()]) :: estimate()
  def estimate(calendar, %Date{} = date, countries) do
    reasons =
      weekday(date) ++
        Enum.flat_map(countries, &(public(calendar, &1, date) ++ school(calendar, &1, date)))

    base = reasons |> Enum.map(&weight/1) |> Enum.max()
    raise_by = if Enum.any?(reasons, &match?({:school, _, _}, &1)), do: 1, else: 0

    %{
      level: Enum.at(@levels, min(base + raise_by, 2)),
      reasons: Enum.reject(reasons, &(&1 == :none)),
      countries: countries
    }
  end

  defp weekday(date) do
    day = Date.day_of_week(date)
    if day in @busy_weekdays, do: [{:weekday, day}], else: [:none]
  end

  defp public(%{public: public}, country, date) do
    days = Map.get(public, country, %{})

    case days[date] do
      nil ->
        for {kind, name} <- [
              long_weekend: long_weekend(days, date),
              day_before: days[Date.add(date, 1)],
              day_after: days[Date.add(date, -1)]
            ],
            name,
            do: {kind, country, name}

      name ->
        [{:holiday, country, name}]
    end
  end

  # The days off in a row around `date` (a weekend day, as it is no holiday):
  # three or more with a holiday among them make a long weekend.
  defp long_weekend(days, date) do
    if off?(days, date) do
      run = off_run(days, date, -1) ++ [date] ++ off_run(days, date, 1)
      holiday = Enum.find(run, &Map.has_key?(days, &1))
      if length(run) >= 3 && holiday, do: days[holiday]
    end
  end

  defp off_run(days, date, step) do
    next = Date.add(date, step)

    cond do
      not off?(days, next) -> []
      step < 0 -> off_run(days, next, step) ++ [next]
      true -> [next | off_run(days, next, step)]
    end
  end

  defp off?(days, date), do: Map.has_key?(days, date) or Date.day_of_week(date) in [6, 7]

  defp school(%{school: school}, country, date) do
    for holiday <- school,
        holiday.country == country,
        Date.compare(holiday.starts_on, date) != :gt,
        Date.compare(Holiday.last_day(holiday), date) != :lt,
        do: {:school, country, holiday.name}
  end

  defp weight(:none), do: 0
  defp weight({:weekday, _}), do: 1
  defp weight({kind, _, _}) when kind in [:holiday, :long_weekend], do: 2
  defp weight({kind, _, _}) when kind in [:day_before, :day_after], do: 1
  defp weight({:school, _, _}), do: 0

  @doc """
  Border day id → its date and expected wait, for each border day of a trip
  (from `Trips.get_trip/2`) whose date is known.
  """
  @spec days(Trip.t()) :: %{integer() => map()}
  def days(%Trip{days: days} = trip) do
    calendar = calendar(trip.holidays)

    for %Day{is_border_day: true} = day <- days,
        date = Trip.day_date(trip, day.position),
        into: %{},
        do: {day.id, Map.put(estimate(calendar, date, countries(day)), :date, date)}
  end

  @doc """
  The nearest departures, up to #{@search_days} days `:earlier` and `:later`
  (never before `today`), whose border days are the quietest within that
  reach, and what each moves; nil for a side where nothing is quieter than
  now. Quieter means a smaller sum over the border days (short 0, medium 1,
  long 2). `:quiet` is true when every border day is already short. Nil
  without a departure date or border days.
  """
  @spec suggestions(Trip.t(), Date.t()) ::
          %{quiet: boolean(), earlier: suggestion() | nil, later: suggestion() | nil} | nil
  def suggestions(%Trip{departure_date: nil}, _today), do: nil

  def suggestions(%Trip{departure_date: departure} = trip, today) do
    border = for %Day{is_border_day: true} = day <- trip.days, do: {day.position, countries(day)}

    if border != [] do
      calendar = calendar(trip.holidays)
      now = score(calendar, border, departure)
      pick = &quietest(calendar, border, departure, now, within(departure, &1, today))
      %{quiet: now == 0, earlier: pick.(-1), later: pick.(1)}
    end
  end

  # The dates up to the search's reach before (`step` -1) or after (1) the
  # departure, nearest first, never before today: a departure already past
  # (an imported trip waits for the owner to start it) has later ones too.
  defp within(departure, step, today) do
    for n <- 1..@search_days,
        date = Date.add(departure, step * n),
        Date.compare(date, today) != :lt,
        do: date
  end

  # The nearest of `dates` (in order of distance) with the lowest score, when
  # that is lower than `now`.
  defp quietest(_calendar, _border, _departure, _now, []), do: nil

  defp quietest(calendar, border, departure, now, dates) do
    {best, date} =
      dates |> Enum.map(&{score(calendar, border, &1), &1}) |> Enum.min_by(&elem(&1, 0))

    if best < now, do: suggestion(calendar, border, departure, date)
  end

  defp score(calendar, border, departure) do
    border
    |> Enum.map(fn {position, countries} ->
      rank(estimate(calendar, Date.add(departure, position - 1), countries).level)
    end)
    |> Enum.sum()
  end

  defp suggestion(calendar, border, departure, date) do
    %{
      departure: date,
      shift: Date.diff(date, departure),
      days:
        for {position, countries} <- border do
          from = Date.add(departure, position - 1)
          to = Date.add(date, position - 1)

          %{
            position: position,
            from: from,
            from_level: estimate(calendar, from, countries).level,
            to: to,
            to_level: estimate(calendar, to, countries).level
          }
        end
    }
  end

  defp rank(level), do: Enum.find_index(@levels, &(&1 == level))
end
