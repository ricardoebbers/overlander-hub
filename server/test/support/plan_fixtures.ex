defmodule Overlander.PlanFixtures do
  @moduledoc """
  A made-up road in open ocean for the trip planner (#203), served by
  `Overlander.FakeOsrm` and `Overlander.FakeOverpass`.

  The road runs along latitude -30 from longitude -20 (the origin) to -26
  (the destination), 100 km a degree. OSRM offers two routes on it: the
  fastest (11 h, no good road) and a better one (12 h, within the 20% allowed:
  BR-000 for the first 300 km and a motorway for the next 100 km, so 67%
  good). On the better road a degree takes 2 h. Five towns lie just off it,
  one a degree, with 5, 1, 4, 6 and 2 lodgings.
  """
  alias Overlander.{FakeOsrm, FakeOverpass}

  @towns [
    {101, "Vila Teste A", -30.01, -21.0},
    {102, "Vila Teste B", -30.01, -22.0},
    {103, "Vila Teste C", -30.01, -23.0},
    {104, "Vila Teste D", -30.01, -24.0},
    {105, "Vila Teste E", -30.01, -25.0}
  ]
  @lodgings %{101 => 5, 102 => 1, 103 => 4, 104 => 6, 105 => 2}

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

  @doc "What the fake Overpass answers: the towns, or the lodgings of those asked about."
  def overpass(query) do
    if query =~ "out count" do
      query
      |> FakeOverpass.arounds()
      |> Enum.map(&lodgings_at/1)
      |> FakeOverpass.counts()
    else
      FakeOverpass.towns(@towns)
    end
  end

  defp lodgings_at([[lat, lon]]) do
    {id, _name, _lat, _lon} =
      Enum.find(@towns, fn {_id, _name, tlat, tlon} -> tlat == lat and tlon == lon end)

    @lodgings[id]
  end
end
