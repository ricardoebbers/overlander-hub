defmodule Overlander.TripsFixtures do
  @moduledoc "Made-up trips for tests. Coordinates sit in open ocean on purpose."

  alias Overlander.Trips

  def trip_fixture(scope, attrs \\ %{}) do
    {:ok, trip} =
      Trips.create_trip(scope, Map.merge(%{name: "Viagem teste", time_zone: "Etc/UTC"}, attrs))

    trip
  end

  @doc """
  A day crossing between Pacific/Tarawa (UTC+12 all year) and Pacific/Auckland
  (UTC+13 in its summer, UTC+12 in its winter), and a departure date in
  Auckland's other season than today's. Its driving lasts 30 minutes on
  today's offsets, which an undecided departure is checked on, and ends 30
  minutes before it starts on that departure date (#135).
  """
  def dst_crossing_day do
    akl = DateTime.new!(Date.utc_today(), ~T[08:00:00], "Pacific/Auckland")

    if akl.utc_offset + akl.std_offset == 13 * 3600 do
      {%{
         time_zone: "Pacific/Auckland",
         end_time_zone: "Pacific/Tarawa",
         drive_start: "08:00",
         drive_end: "07:30"
       }, ~D[2027-07-15]}
    else
      {%{
         time_zone: "Pacific/Tarawa",
         end_time_zone: "Pacific/Auckland",
         drive_start: "08:00",
         drive_end: "08:30"
       }, ~D[2027-01-15]}
    end
  end

  def stop_attrs(attrs \\ %{}),
    do: Map.merge(%{name: "Ponto", kind: "rest", coordinates: "-30.5, -20.25"}, attrs)

  def lodging_attrs(attrs \\ %{}),
    do: Map.merge(%{name: "Pousada Teste", coordinates: "-30.5, -20.25"}, attrs)

  def document_attrs(attrs \\ %{}),
    do: Map.merge(%{owner: "person", owner_name: "Pessoa Teste", kind: "Passaporte"}, attrs)
end
