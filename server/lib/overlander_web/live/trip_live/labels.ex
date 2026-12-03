defmodule OverlanderWeb.TripLive.Labels do
  @moduledoc "Translated labels and date formats shared by the trip pages."

  use Gettext, backend: OverlanderWeb.Gettext

  alias Overlander.Trips.{Contact, Day, Document, Lodging, Stop, Trip}

  def state("planned"), do: gettext("Planned")
  def state("in_progress"), do: gettext("In progress")
  def state("finished"), do: gettext("Finished")
  def state(other), do: other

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
  def category("consulate"), do: gettext("Consulate")
  def category("garage"), do: gettext("Garage")
  def category("emergency"), do: gettext("Emergency")
  def category("other"), do: gettext("Other")
  def category(other), do: other

  def category_options, do: Enum.map(Contact.categories(), &{category(&1), &1})

  def document_owner("person"), do: gettext("Person")
  def document_owner("pet"), do: gettext("Pet")
  def document_owner("car"), do: gettext("Car")
  def document_owner(other), do: other

  def document_owner_options, do: Enum.map(Document.owners(), &{document_owner(&1), &1})

  @doc ~s|What a border day's requirement lacks, from `Overlander.Trips.uncovered_requirements/1`.|
  def gap({:missing, kind}), do: gettext("%{kind}: no document of this kind", kind: kind)

  def gap({:expires, %Document{} = document}) do
    gettext("%{kind} (%{whose}) expires on %{date}, before this day",
      kind: document.kind,
      whose: document.owner_name || document_owner(document.owner),
      date: date(document.valid_until)
    )
  end

  @doc ~s|"2 nights, check-out Day 3 · Tue 12/05 · check-in from 14:00 · check-out by 11:00"|
  def stay(%Trip{} = trip, position, %Lodging{} = lodging) do
    [
      ngettext(
        "%{count} night, check-out %{day}",
        "%{count} nights, check-out %{day}",
        lodging.nights,
        day: day_heading(trip, position + lodging.nights)
      ),
      lodging.check_in &&
        gettext("check-in from %{time}", time: Calendar.strftime(lodging.check_in, "%H:%M")),
      lodging.check_out &&
        gettext("check-out by %{time}", time: Calendar.strftime(lodging.check_out, "%H:%M"))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  @doc ~s|"On the road 08:00–17:30" on a day with legs (alerts use parked rules outside it); nil on a rest day.|
  def driving(%Day{legs: []}), do: nil
  def driving(%Day{drive_start: nil, drive_end: nil}), do: gettext("On the road all day")

  def driving(%Day{drive_start: start, drive_end: nil}),
    do: gettext("On the road from %{time}", time: Calendar.strftime(start, "%H:%M"))

  def driving(%Day{drive_start: nil, drive_end: finish}),
    do: gettext("On the road until %{time}", time: Calendar.strftime(finish, "%H:%M"))

  def driving(%Day{drive_start: start, drive_end: finish}),
    do:
      gettext("On the road %{start}–%{end}",
        start: Calendar.strftime(start, "%H:%M"),
        end: Calendar.strftime(finish, "%H:%M")
      )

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
    |> Enum.map(&directions_url/1)
  end

  defp directions_url(stops) do
    [origin | rest] = Enum.map(stops, &"#{coordinate(&1.lat)},#{coordinate(&1.lon)}")
    {waypoints, [destination]} = Enum.split(rest, -1)

    query =
      [api: 1, origin: origin, destination: destination] ++
        if(waypoints == [], do: [], else: [waypoints: Enum.join(waypoints, "|")]) ++
        [travelmode: "driving"]

    "https://www.google.com/maps/dir/?" <> URI.encode_query(query)
  end
end
