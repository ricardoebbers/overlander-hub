defmodule OverlanderWeb.TripLive.Labels do
  @moduledoc "Translated labels and date formats shared by the trip pages."

  use Gettext, backend: OverlanderWeb.Gettext

  alias Overlander.Trips
  alias Overlander.Trips.{Contact, Day, Document, Holiday, Lodging, Road, Stop, Traveller, Trip}

  def state("planned"), do: gettext("Planned")
  def state("in_progress"), do: gettext("In progress")
  def state("finished"), do: gettext("Finished")
  def state(other), do: other

  @doc "The `<.status>` level that goes with a trip state's words: a trip on the road is green."
  def state_level("in_progress"), do: :green
  def state_level(_state), do: :grey

  def kind("start"), do: gettext("Start")
  def kind("fuel"), do: gettext("Fuel")
  def kind("charger"), do: gettext("Charger")
  def kind("rest"), do: gettext("Rest")
  def kind("border"), do: gettext("Border")
  def kind("sight"), do: gettext("Sightseeing")
  def kind("lodging"), do: gettext("Lodging")
  def kind("end"), do: gettext("Arrival")
  def kind(other), do: other

  def kind_options, do: Enum.map(Stop.kinds(), &{kind(&1), &1})

  def category("insurer"), do: gettext("Insurer")
  def category("vet"), do: gettext("Vet")
  def category("pet_shop"), do: gettext("Pet shop")
  def category("consulate"), do: gettext("Consulate")
  def category("garage"), do: gettext("Garage")
  def category("hospital"), do: gettext("Hospital")
  def category("charger"), do: gettext("Charger")
  def category("emergency"), do: gettext("Emergency")
  def category("other"), do: gettext("Other")
  def category(other), do: other

  def category_options, do: Enum.map(Contact.categories(), &{category(&1), &1})

  @doc """
  What the nearest help's distances are measured from
  (`Overlander.Trips.nearest_help/3`), naming the age limit of a position.
  """
  def help_from({:phone, at}, now) do
    gettext(
      "Nearest first, in a straight line from the phone's position %{minutes} min ago (a position counts for %{limit} min). Contacts without a place come last, by city.",
      # Rounded up, so a position from seconds ago reads "1 min ago", not "0".
      minutes: max(div(DateTime.diff(now, at, :second) + 59, 60), 1),
      limit: Trips.recent_position_minutes()
    )
  end

  def help_from(:stops, _now) do
    gettext(
      "No phone position in the last %{limit} min: nearest first, in a straight line from the closest of today's stops. Contacts without a place come last, by city.",
      limit: Trips.recent_position_minutes()
    )
  end

  def help_from(nil, _now) do
    gettext(
      "No phone position in the last %{limit} min and no stops today: contacts listed by city.",
      limit: Trips.recent_position_minutes()
    )
  end

  @doc ~s|A distance in km: "12 km", or "under 1 km".|
  def distance(km) when km < 1, do: gettext("under 1 km")
  def distance(km), do: gettext("%{km} km", km: round(km))

  @doc ~s|A driving time, to the nearest minute: "45 min", "2 h 05 min".|
  def duration(seconds) do
    minutes = round(seconds / 60)

    case div(minutes, 60) do
      0 -> gettext("%{minutes} min", minutes: minutes)
      hours -> gettext("%{hours} h %{minutes} min", hours: hours, minutes: pad(rem(minutes, 60)))
    end
  end

  defp pad(minutes), do: minutes |> Integer.to_string() |> String.pad_leading(2, "0")

  @doc """
  A leg's road figures from `Overlander.Trips.Leg.drive/1`: "123 km · 2 h 05
  min by road", or that they are being looked up, or why there are none.
  """
  def leg_drive({metres, seconds}),
    do:
      gettext("%{distance} · %{time} by road",
        distance: distance(metres / 1000),
        time: duration(seconds)
      )

  def leg_drive(:no_road),
    do:
      gettext(
        "No road found between these stops: one may be away from any road. Move or remove it and the road is looked up again."
      )

  def leg_drive(:failed), do: gettext("The road service could not be reached.")

  def leg_drive(:unknown), do: gettext("Looking up the road between these stops…")

  @doc "A leg's road level for `<.status>`, from `Overlander.Trips.Leg.drive/1`."
  def leg_drive_level({_metres, _seconds}), do: :green
  def leg_drive_level(:no_road), do: :red
  def leg_drive_level(:failed), do: :yellow

  @doc ~s|A day's road figures from `Overlander.Trips.road_figures/1`: "By road: 246 km · 4 h 10 min".|
  def day_drive(%{metres: metres, seconds: seconds}),
    do:
      gettext("By road: %{distance} · %{time}",
        distance: distance(metres / 1000),
        time: duration(seconds)
      )

  @doc "What a day's driving hours lack for its driving time."
  def shortfall(%{seconds: seconds, short: short}) do
    gettext("Driving takes %{time}: %{short} more than the day's driving hours.",
      time: duration(seconds),
      short: duration(short)
    )
  end

  @doc """
  The trip's totals from `Overlander.Trips.road_figures/1`: "3 days · 512 km ·
  8 h 20 min at the wheel · 4 h 10 min per driving day on average", or the
  number of legs the figures wait for.
  """
  def totals(%Trip{days: days}, figures) do
    count = ngettext("%{count} day", "%{count} days", length(days))

    cond do
      figures.missing > 0 ->
        count <>
          " · " <>
          ngettext(
            "distance and driving time once %{count} more leg has a road",
            "distance and driving time once %{count} more legs have a road",
            figures.missing
          )

      figures.driving_days > 0 ->
        count <>
          " · " <>
          gettext("%{distance} · %{time} at the wheel · %{average} per driving day on average",
            distance: distance(figures.metres / 1000),
            time: duration(figures.seconds),
            average: duration(figures.seconds / figures.driving_days)
          )

      true ->
        count
    end
  end

  def document_owner("person"), do: gettext("Person")
  def document_owner("pet"), do: gettext("Pet")
  def document_owner("car"), do: gettext("Car")
  def document_owner(other), do: other

  def document_owner_options, do: Enum.map(Document.owners(), &{document_owner(&1), &1})

  @doc ~s|What a border day's requirement lacks, from `Overlander.Trips.uncovered_requirements/1`.|
  def gap({:missing, kind}), do: gettext("%{kind}: no document of this kind", kind: kind)

  def gap({:lacks, kind, %Traveller{} = traveller}),
    do: gettext("%{kind}: none for %{name}", kind: kind, name: traveller.name)

  def gap({:expires, %Document{} = document}) do
    gettext("%{kind} (%{whose}) expires on %{date}, before this day",
      kind: document.kind,
      whose: document.owner_name || document_owner(document.owner),
      date: date(document.valid_until)
    )
  end

  @doc """
  "2 nights, check-out Day 3 · Tue 12/05 · check-in from 14:00 · check-out by 11:00".
  Check-in is in the zone the day ends in, check-out in the zone the check-out
  day starts in; both times name their zone when the day crosses zones or
  the two differ.
  """
  def stay(%Trip{} = trip, position, %Lodging{} = lodging) do
    {check_in_zone, check_out_zone, named?} = stay_zones(trip, position, lodging.nights)

    [
      ngettext(
        "%{count} night, check-out %{day}",
        "%{count} nights, check-out %{day}",
        lodging.nights,
        day: day_heading(trip, position + lodging.nights)
      ),
      lodging.check_in &&
        gettext("check-in from %{time}", time: clock(lodging.check_in, check_in_zone, named?)),
      lodging.check_out &&
        gettext("check-out by %{time}", time: clock(lodging.check_out, check_out_zone, named?))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  # A check-out after the last day stays in the zone of the check-in.
  defp stay_zones(trip, position, nights) do
    {start, check_in_zone} = Day.zones(day_at(trip, position) || %Day{}, trip)

    check_out_zone =
      case day_at(trip, position + nights) do
        nil -> check_in_zone
        day -> day |> Day.zones(trip) |> elem(0)
      end

    {check_in_zone, check_out_zone, start != check_in_zone or check_in_zone != check_out_zone}
  end

  defp day_at(%Trip{days: days}, position), do: Enum.find(days, &(&1.position == position))

  @doc """
  "On the road 08:00–17:30" on a day with legs (alerts use parked rules
  outside it); nil on a rest day. On a day that crosses zones each time names
  its zone: "On the road 08:00 (Pacific/Auckland)–17:30 (Pacific/Chatham)".
  """
  def driving(%Trip{}, %Day{legs: []}), do: nil
  def driving(%Trip{}, %Day{drive_start: nil, drive_end: nil}), do: gettext("On the road all day")

  def driving(%Trip{} = trip, %Day{} = day) do
    {from, to} = Day.zones(day, trip)
    start = day.drive_start && clock(day.drive_start, from, from != to)
    finish = day.drive_end && clock(day.drive_end, to, from != to)

    case {start, finish} do
      {start, nil} -> gettext("On the road from %{time}", time: start)
      {nil, finish} -> gettext("On the road until %{time}", time: finish)
      {start, finish} -> gettext("On the road %{start}–%{end}", start: start, end: finish)
    end
  end

  @doc """
  "Time zone: Pacific/Chatham" for a day in another zone than the trip's,
  "Crosses time zones: Pacific/Auckland → Pacific/Chatham" for one that
  crosses, nil for a day in the trip's zone.
  """
  def day_zone(%Trip{time_zone: trip_zone} = trip, %Day{} = day) do
    case Day.zones(day, trip) do
      {^trip_zone, ^trip_zone} -> nil
      {zone, zone} -> gettext("Time zone: %{zone}", zone: zone)
      {from, to} -> gettext("Crosses time zones: %{from} → %{to}", from: from, to: to)
    end
  end

  @doc """
  "Ponto A: dawn 05:12 · sunrise 05:40 · sunset 18:02 · dusk 18:30", the sun
  at one end of a day from `Overlander.Trips.Daylight.day/2`, in `zone`. Polar
  day and night say so instead of a time; on a day that crosses zones the
  stop names its zone.
  """
  def sun_times(%Trip{} = trip, %Day{} = day, {stop, zone, %{sun: sun, light: light}}) do
    {from, to} = Day.zones(day, trip)
    place = if from == to, do: stop.name, else: "#{stop.name} (#{zone})"

    times =
      case {sun, light} do
        {:up, _} ->
          [gettext("the sun does not set (polar day)")]

        {:down, :down} ->
          [gettext("the sun does not rise (polar night), dark all day")]

        {:down, {dawn, dusk}} ->
          [
            gettext("the sun does not rise (polar night)"),
            gettext("twilight %{from}–%{to}",
              from: clock_at(dawn, zone),
              to: clock_at(dusk, zone)
            )
          ]

        {{rise, set}, :up} ->
          [
            gettext("sunrise %{time}", time: clock_at(rise, zone)),
            gettext("sunset %{time}", time: clock_at(set, zone)),
            gettext("twilight all night, never dark")
          ]

        {{rise, set}, {dawn, dusk}} ->
          [
            gettext("dawn %{time}", time: clock_at(dawn, zone)),
            gettext("sunrise %{time}", time: clock_at(rise, zone)),
            gettext("sunset %{time}", time: clock_at(set, zone)),
            gettext("dusk %{time}", time: clock_at(dusk, zone))
          ]
      end

    place <> ": " <> Enum.join(times, " · ")
  end

  @doc ~s|An instant as "HH:MM" on the wall clock of `zone`.|
  def clock_at(%DateTime{} = at, zone),
    do: at |> DateTime.shift_zone!(zone) |> Calendar.strftime("%H:%M")

  @doc """
  "25 minutes of driving before first light · 10 minutes after dark" from
  `Overlander.Trips.Daylight.day/2`'s minutes in the dark; nil when there are none.
  """
  def dark({0, 0}), do: nil

  def dark({before, later}) do
    [
      before > 0 &&
        ngettext(
          "%{count} minute of driving before first light",
          "%{count} minutes of driving before first light",
          before
        ),
      later > 0 &&
        ngettext(
          "%{count} minute of driving after dark",
          "%{count} minutes of driving after dark",
          later
        )
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  @doc "Why a day with legs has no sun times or no dark-driving check."
  def no_daylight(:no_stops), do: gettext("No sun times: this day's legs have no stops yet.")

  def no_daylight(:no_date),
    do: gettext("No sun times until the departure date is decided.")

  def no_daylight(:no_hours),
    do: gettext("No check for driving in the dark: this day has no driving hours.")

  defp clock(time, zone, named?) do
    hours = Calendar.strftime(time, "%H:%M")
    if named?, do: "#{hours} (#{zone})", else: hours
  end

  @doc ~S|tel: link for a phone number as typed: "+00 (00) 0000-0000" → "tel:+000000000000".|
  def tel_url(phone), do: "tel:" <> String.replace(phone, ~r/[^0-9+]/, "")

  @doc ~s|"Departure: 10/05/2026 08:00 (America/Sao_Paulo)", or a note that the date is open.|
  def departure(%Trip{departure_date: nil}), do: gettext("Departure date to be decided")

  def departure(%Trip{} = trip) do
    date = date(trip.departure_date)

    time =
      if trip.departure_time, do: " " <> Calendar.strftime(trip.departure_time, "%H:%M"), else: ""

    gettext("Departure: %{when} (%{zone})", when: date <> time, zone: trip.time_zone)
  end

  @doc ~s|"10/05/2026" in the UI language's order.|
  def date(%Date{} = date), do: Calendar.strftime(date, gettext("%d/%m/%Y"))

  @doc ~s|"Day 3 · Wed 12/05", or just "Day 3" while the departure is undecided.|
  def day_heading(%Trip{} = trip, position) do
    case Trip.day_date(trip, position) do
      nil ->
        gettext("Day %{n}", n: position)

      date ->
        gettext("Day %{n} · %{weekday} %{date}",
          n: position,
          weekday: weekday(Date.day_of_week(date)),
          date: Calendar.strftime(date, gettext("%d/%m"))
        )
    end
  end

  defp weekday(1), do: pgettext("weekday", "Mon")
  defp weekday(2), do: pgettext("weekday", "Tue")
  defp weekday(3), do: pgettext("weekday", "Wed")
  defp weekday(4), do: pgettext("weekday", "Thu")
  defp weekday(5), do: pgettext("weekday", "Fri")
  defp weekday(6), do: pgettext("weekday", "Sat")
  defp weekday(7), do: pgettext("weekday", "Sun")

  @doc "OpenStreetMap link for a stop."
  def map_url(%{lat: lat, lon: lon}) do
    {lat, lon} = {coordinate(lat), coordinate(lon)}
    "https://www.openstreetmap.org/?mlat=#{lat}&mlon=#{lon}#map=14/#{lat}/#{lon}"
  end

  # Plain decimals: interpolating a float under 1.0e-4 gives "5.0e-5", which
  # map links don't read as a position (a stop next to the equator).
  # Six decimals is about 11 cm.
  defp coordinate(value), do: :erlang.float_to_binary(value / 1, [{:decimals, 6}, :compact])

  # Google "Maps URLs" take up to 3 waypoints when the link opens in a mobile
  # browser (9 elsewhere), so one part is origin, 3 waypoints and destination:
  # https://developers.google.com/maps/documentation/urls/get-started#directions-action
  @directions_stops 5

  def directions_stops, do: @directions_stops

  @doc """
  Google Maps driving directions through the stops, in order: one URL per part
  of at most #{@directions_stops} stops, consecutive parts sharing their boundary
  stop; `[]` for fewer than two stops.
  """
  @spec directions_urls([map()]) :: [String.t()]
  def directions_urls(stops) do
    stops
    |> Enum.chunk_every(@directions_stops, @directions_stops - 1)
    |> Enum.reject(&match?([_], &1))
    |> Enum.map(&directions_url(&1, "driving"))
  end

  @doc "Google Maps walking directions from a stay candidate to a supermarket near it (#120)."
  def walking_url(from, to), do: directions_url([from, to], "walking")

  defp directions_url(stops, mode) do
    [origin | rest] = Enum.map(stops, &"#{coordinate(&1.lat)},#{coordinate(&1.lon)}")
    {waypoints, [destination]} = Enum.split(rest, -1)

    query =
      [api: 1, origin: origin, destination: destination] ++
        if(waypoints == [], do: [], else: [waypoints: Enum.join(waypoints, "|")]) ++
        [travelmode: mode]

    "https://www.google.com/maps/dir/?" <> URI.encode_query(query)
  end

  # ── Roads (#122) ───────────────────────────────────────────────────────

  def road_state("fine"), do: gettext("Fine")
  def road_state("attention"), do: gettext("Attention")
  def road_state("risk"), do: gettext("Risk")
  def road_state("no_recent_data"), do: gettext("No recent data")
  def road_state(other), do: other

  def road_state_options, do: Enum.map(Road.states(), &{road_state(&1), &1})

  @doc "The `<.status>` level of a road state: no recent data is grey, like a source never seen."
  def road_level("fine"), do: :green
  def road_level("attention"), do: :yellow
  def road_level("risk"), do: :red
  def road_level(_state), do: :grey

  @doc "A day's worst road state (`Road.worst/1`), in a sentence of its own."
  def day_roads("fine"), do: gettext("Roads: fine")
  def day_roads("attention"), do: gettext("Roads: attention")
  def day_roads("risk"), do: gettext("Roads: risk")
  def day_roads(_state), do: gettext("Roads: no recent data")

  @doc ~s|"183 km · 60% dual carriageway · toll: 2 plazas · Operator · paved", what is known of it.|
  def road_facts(%Road{} = road) do
    [
      road.distance_km && distance(road.distance_km),
      road.dual_carriageway_pct &&
        gettext("%{pct}% dual carriageway", pct: road.dual_carriageway_pct),
      road.toll && gettext("toll: %{toll}", toll: road.toll),
      road.operator,
      road.surface
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  @doc ~s|"checked on 20/11/2026", or "never checked".|
  def road_checked(%Road{checked_on: nil}), do: gettext("never checked")
  def road_checked(%Road{checked_on: on}), do: gettext("checked on %{date}", date: date(on))

  @doc "Why a road is to be checked (again): never checked, or older than the trip's limit."
  def check_again(%Trip{}, %Road{checked_on: nil}), do: gettext("Check it")

  def check_again(%Trip{road_check_days: days}, %Road{}),
    do:
      ngettext(
        "Check again: older than %{count} day",
        "Check again: older than %{count} days",
        days
      )

  @doc "The reminder the day before a day (`Overlander.Trips.road_reminder/2`)."
  def road_reminder(%Trip{} = trip, {%Day{position: position}, count}) do
    ngettext(
      "Tomorrow is %{day}: %{count} road to check again",
      "Tomorrow is %{day}: %{count} roads to check again",
      count,
      day: day_heading(trip, position)
    )
  end

  # ── Border waits (#121) ────────────────────────────────────────────────

  @doc "A holiday calendar entry's kind."
  def holiday_kind("public"), do: gettext("Public holiday")
  def holiday_kind("school"), do: gettext("School holidays")
  def holiday_kind(other), do: other

  def holiday_kind_options, do: Enum.map(Holiday.kinds(), &{holiday_kind(&1), &1})

  @doc ~s|"12/03/2030", or "12/03/2030 – 20/03/2030" for a period.|
  def holiday_dates(%Holiday{starts_on: from, ends_on: to}) when to in [nil, from], do: date(from)
  def holiday_dates(%Holiday{starts_on: from, ends_on: to}), do: date(from) <> " – " <> date(to)

  @doc "An expected wait at a border (`Trips.BorderWait`), in words."
  def wait(:short), do: gettext("Short wait")
  def wait(:medium), do: gettext("Medium wait")
  def wait(:long), do: gettext("Long wait")

  @doc "The `<.status>` level of an expected wait."
  def wait_level(:short), do: :green
  def wait_level(:medium), do: :yellow
  def wait_level(:long), do: :red

  @doc "A reason that led to an expected wait."
  def wait_reason({:weekday, 1}), do: gettext("Monday")
  def wait_reason({:weekday, 5}), do: gettext("Friday")
  def wait_reason({:weekday, 7}), do: gettext("Sunday")

  def wait_reason({:holiday, country, name}),
    do: gettext("Public holiday in %{country}: %{name}", country: country, name: name)

  def wait_reason({:long_weekend, country, name}),
    do: gettext("Long weekend in %{country} (%{name})", country: country, name: name)

  def wait_reason({:day_before, country, name}),
    do:
      gettext("Day before a public holiday in %{country} (%{name})", country: country, name: name)

  def wait_reason({:day_after, country, name}),
    do:
      gettext("Day after a public holiday in %{country} (%{name})", country: country, name: name)

  def wait_reason({:school, country, name}),
    do: gettext("School holidays in %{country} (%{name})", country: country, name: name)

  @doc "What an estimate is based on: the date the owner last checked the calendar."
  def wait_as_of(%Trip{holidays_checked_on: nil}),
    do: gettext("Estimate · holiday calendar not checked yet")

  def wait_as_of(%Trip{holidays_checked_on: on}),
    do: gettext("Estimate · holiday calendar checked on %{date}", date: date(on))

  @doc ~s|"Fri 12/03" (or in another `format`), a date with its weekday.|
  def weekday_date(%Date{} = date, format \\ gettext("%d/%m")),
    do:
      gettext("%{weekday} %{date}",
        weekday: weekday(Date.day_of_week(date)),
        date: Calendar.strftime(date, format)
      )

  # Booking sites whose listing links take the stay's dates, and their names
  # for them (#120), as the sites' own listing links use them. Never fetched:
  # the dates only go into the link, and a site that ignores them still opens
  # the listing.
  defp booking_sites do
    [
      {~r/(^|\.)booking\.com$/, ~r//, {"checkin", "checkout"}},
      {~r/^(www\.)?airbnb\.(com|[a-z]{2}|com\.[a-z]{2}|co\.[a-z]{2})$/, ~r{^/rooms/},
       {"check_in", "check_out"}}
    ]
  end

  @doc """
  A stay's link with its check-in date and the check-out `nights` days later
  filled in, when it is a listing on a known booking site (Booking.com,
  Airbnb) and the date is known; otherwise the link as it is. Returns
  `{url, dated?}`.
  """
  @spec booking_url(String.t(), Date.t() | nil, pos_integer()) :: {String.t(), boolean()}
  def booking_url(url, nil, _nights), do: {url, false}

  def booking_url(url, %Date{} = check_in, nights) do
    uri = URI.parse(url)
    host = String.downcase(uri.host || "")

    case Enum.find(booking_sites(), fn {hosts, paths, _} ->
           Regex.match?(hosts, host) and Regex.match?(paths, uri.path || "")
         end) do
      {_hosts, _paths, {from, to}} ->
        dates = [{from, check_in}, {to, Date.add(check_in, nights)}]
        # Other parameters stay as they were; earlier dates give way.
        kept =
          for pair <- String.split(uri.query || "", "&", trim: true),
              not String.starts_with?(pair, [from <> "=", to <> "="]),
              do: pair

        query = Enum.join(kept ++ for({key, date} <- dates, do: "#{key}=#{date}"), "&")
        {URI.to_string(%{uri | query: query}), true}

      nil ->
        {url, false}
    end
  end

  @doc """
  A night's searches on Booking.com and Airbnb (#204), `[{site, url}]`: the
  `town`, the dates when known (check-out `nights` later), and the `people`
  and `pets` on the travellers list when there are any (else the site's
  default). Only opened in the browser: the server never fetches them, as
  neither site has a public API.
  """
  # shortcut: undocumented search parameters, not checked on the live sites, revisit with #237
  @spec stay_searches(
          String.t(),
          Date.t() | nil,
          pos_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          [{String.t(), String.t()}]
  def stay_searches(town, check_in, nights, people, pets) do
    dates =
      if check_in, do: [{"checkin", check_in}, {"checkout", Date.add(check_in, nights)}], else: []

    booking =
      [{"ss", town}] ++
        dates ++
        if(people > 0, do: [{"group_adults", people}], else: []) ++
        if(pets > 0, do: [{"nflt", "hotelfacility=4"}], else: [])

    airbnb =
      dates ++
        if(people > 0, do: [{"adults", people}], else: []) ++
        if pets > 0, do: [{"pets", pets}], else: []

    [
      {"Booking.com", "https://www.booking.com/searchresults.html?" <> URI.encode_query(booking)},
      {"Airbnb",
       "https://www.airbnb.com/s/#{URI.encode(town, &URI.char_unreserved?/1)}/homes" <>
         if(airbnb != [], do: "?" <> URI.encode_query(airbnb), else: "")}
    ]
  end
end
