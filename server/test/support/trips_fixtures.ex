defmodule Overlander.TripsFixtures do
  @moduledoc "Made-up trips for tests. Coordinates sit in open ocean on purpose."

  alias Overlander.Trips

  def trip_fixture(scope, attrs \\ %{}) do
    {:ok, trip} =
      Trips.create_trip(scope, Map.merge(%{name: "Viagem teste", time_zone: "Etc/UTC"}, attrs))

    trip
  end

  def stop_attrs(attrs \\ %{}),
    do: Map.merge(%{name: "Ponto", kind: "rest", coordinates: "-30.5, -20.25"}, attrs)

  def lodging_attrs(attrs \\ %{}),
    do: Map.merge(%{name: "Pousada Teste", coordinates: "-30.5, -20.25"}, attrs)

  def document_attrs(attrs \\ %{}),
    do: Map.merge(%{owner: "person", owner_name: "Pessoa Teste", kind: "Passaporte"}, attrs)
end
