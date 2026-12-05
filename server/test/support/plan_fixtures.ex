defmodule Overlander.PlanFixtures do
  @moduledoc """
  A made-up road in open ocean for the trip planner (#203), served by
  `Overlander.FakeOsrm` and `Overlander.FakeOverpass`.

  The road runs along latitude -30 from longitude -20 (the origin) to -26
  (the destination), 100 km a degree. OSRM offers two routes on it: the
  fastest (11 h, no good road) and a better one (12 h, within the 20% allowed:
  BR-000 for the first 300 km and a motorway for the next 100 km, so 67%
  good). On the better road a degree takes 2 h. Five towns lie just off it,
  one a degree, with 5, 1, 4, 6 and 2 lodgings, and two villages (#209),
  asked for only where no town fits a day: one 300 km from the origin with
  8 lodgings, one 450 km from it with 9. In OpenStreetMap the road runs on
  dual carriageways from longitude -23 (town C, 300 km from the origin) on
  (#208): of the points asked about, every half degree, those from -23 on.
  """
  alias Overlander.{FakeOsrm, FakeOverpass}

  @towns [
    {101, "Vila Teste A", -30.01, -21.0},
    {102, "Vila Teste B", -30.01, -22.0},
    {103, "Vila Teste C", -30.01, -23.0},
    {104, "Vila Teste D", -30.01, -24.0},
    {105, "Vila Teste E", -30.01, -25.0}
  ]
  @villages [
    {201, "Aldeia Teste", -30.02, -23.0},
    {202, "Aldeia Teste Longe", -30.02, -24.5}
  ]
  @lodgings %{101 => 5, 102 => 1, 103 => 4, 104 => 6, 105 => 2, 201 => 8, 202 => 9}

  def origin, do: %{name: "Porto Teste", lat: -30.0, lon: -20.0}
  def destination, do: %{name: "Cais Teste", lat: -30.0, lon: -26.0}
  def towns, do: @towns

  def line, do: for(i <- 0..12, do: [-30.0, -20.0 - i / 2])

  def better_road do
    %{
      points: line(),
      metres: 600_000,
      seconds: 43_200,
      steps:
        for i <- 1..6 do
          %{
            metres: 100_000,
            seconds: 7_200,
            ref: if(i <= 3, do: "BR-000"),
            classes: if(i == 4, do: ["motorway"], else: [])
          }
        end
    }
  end

  def fastest_road do
    %{
      points: line(),
      metres: 600_000,
      seconds: 39_600,
      steps: for(_ <- 1..6, do: %{metres: 100_000, seconds: 6_600, ref: "XX-1"})
    }
  end

  @doc "Starts both fakes with the road and its towns."
  def start_services! do
    FakeOsrm.start!(fn _ -> FakeOsrm.routes([fastest_road(), better_road()]) end)
    FakeOverpass.start!(&overpass/1)
  end

  @doc """
  What the fake Overpass answers: the towns, the villages (wherever asked,
  as Overpass would answer a longer stretch), the lodgings of those asked
  about, or the dual carriageways at the points asked about.
  """
  def overpass(query) do
    cond do
      query =~ "highway" ->
        query
        |> FakeOverpass.points()
        |> Enum.map(&dual_at/1)
        |> FakeOverpass.counts()

      query =~ "out count" ->
        query
        |> FakeOverpass.arounds()
        |> Enum.map(&lodgings_at/1)
        |> FakeOverpass.counts()

      query =~ "village" ->
        FakeOverpass.towns(@villages, "village")

      true ->
        FakeOverpass.towns(@towns)
    end
  end

  # Dual carriageways from longitude -23 on: one way counted, else none.
  defp dual_at([_lat, lon]) when lon <= -23.0, do: 1
  defp dual_at(_point), do: 0

  defp lodgings_at([[lat, lon]]) do
    {id, _name, _lat, _lon} =
      Enum.find(@towns ++ @villages, fn {_id, _name, tlat, tlon} ->
        tlat == lat and tlon == lon
      end)

    @lodgings[id]
  end
end
