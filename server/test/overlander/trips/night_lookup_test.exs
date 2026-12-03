defmodule Overlander.Trips.NightLookupTest do
  # A night's stays and help from OpenStreetMap (#204), through a fake
  # Overpass API. Made-up places in open ocean only. The Overpass process is
  # shared, so these run one at a time.
  use Overlander.DataCase, async: false

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.FakeOverpass
  alias Overlander.Trips
  alias Overlander.Trips.Supermarket

  # 0.01° of latitude is about 1.1 km.
  @places [
    {1, -30.52, -20.5, %{"tourism" => "hotel", "name" => "Hotel Longe", "phone" => "+00 1"}},
    {2, -30.501, -20.5,
     %{"tourism" => "guest_house", "name" => "Pousada Teste", "pets" => "yes"}},
    # The same guesthouse mapped again as an outline: found once.
    {:way, 3, -30.5011, -20.5, %{"tourism" => "guest_house", "name" => "Pousada Teste"}},
    {4, -30.503, -20.5, %{"shop" => "supermarket", "name" => "Mercado Perto"}},
    {5, -30.53, -20.5, %{"shop" => "supermarket", "name" => "Mercado Longe"}},
    {6, -30.51, -20.5,
     %{"amenity" => "veterinary", "name" => "Vet A", "opening_hours" => "24/7"}},
    {7, -30.52, -20.5, %{"amenity" => "veterinary", "name" => "Vet B"}},
    {8, -30.53, -20.5, %{"amenity" => "veterinary", "name" => "Vet C"}},
    {9, -30.54, -20.5, %{"amenity" => "veterinary", "name" => "Vet D"}},
    {10, -30.505, -20.5, %{"shop" => "car_repair", "name" => "Oficina Teste"}}
  ]

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-05-10]})
    for _ <- 1..2, do: {:ok, _} = Trips.add_day(scope, trip)
    FakeOverpass.start!(fn _query -> FakeOverpass.places(@places) end)
    %{scope: scope, owner: owner, trip: trip}
  end

  defp trip_and_day(scope, trip, position) do
    trip = Trips.get_trip(scope, trip.id)
    {trip, Enum.find(trip.days, &(&1.position == position))}
  end

  test "a night is where the day ends: its last stop, else its stay, else none", %{
    scope: scope,
    trip: trip
  } do
    {trip_now, day} = trip_and_day(scope, trip, 1)
    assert Trips.night_place(trip_now, day) == nil

    {:ok, _} = Trips.add_lodging(scope, day, lodging_attrs(%{name: "Hotel Teste", nights: 2}))
    {trip_now, day} = trip_and_day(scope, trip, 1)
    assert %{name: "Hotel Teste"} = Trips.night_place(trip_now, day)

    {:ok, _} = Trips.add_day_stop(scope, day, stop_attrs(%{name: "Vila Teste A"}))
    {_trip, day} = trip_and_day(scope, trip, 1)
    {:ok, _} = Trips.add_day_stop(scope, day, stop_attrs(%{name: "Vila Teste B"}))
    {trip_now, day} = trip_and_day(scope, trip, 1)
    assert %{name: "Vila Teste B"} = Trips.night_place(trip_now, day)

    # Day 2 sleeps at day 1's stay of two nights: no night of its own, even
    # with a day trip's stop.
    {trip_now, rest} = trip_and_day(scope, trip, 2)
    assert Trips.night_place(trip_now, rest) == nil
    {:ok, _} = Trips.add_day_stop(scope, rest, stop_attrs(%{name: "Mirante Teste"}))
    {trip_now, rest} = trip_and_day(scope, trip, 2)
    assert Trips.night_place(trip_now, rest) == nil
  end

  test "finds stays nearest first with their supermarkets, and the nearest help of each kind" do
    assert {:ok, %{stays: stays, help: help}} = Trips.look_up_night(%{lat: -30.5, lon: -20.5})

    assert [
             %{name: "Pousada Teste", pets: true, supermarkets: [%{name: "Mercado Perto"}]},
             %{name: "Hotel Longe", pets: false, phone: "+00 1", supermarkets: []}
           ] = stays

    assert_in_delta hd(stays).km, 0.11, 0.01

    # Three vets at most, then the garage, in the order of the contact kinds.
    assert Enum.map(help, &{&1.kind, &1.name}) == [
             {"vet", "Vet A"},
             {"vet", "Vet B"},
             {"vet", "Vet C"},
             {"garage", "Oficina Teste"}
           ]
  end

  test "Overpass not answering is an error and stores nothing" do
    FakeOverpass.start!(fn _query -> {503, "busy"} end)
    assert Trips.look_up_night(%{lat: -30.5, lon: -20.5}) == {:error, :unavailable}
  end

  test "adds what was ticked as candidates and contacts, and never twice", %{
    scope: scope,
    trip: trip
  } do
    {trip_now, day} = trip_and_day(scope, trip, 1)

    {:ok, %{stays: [pousada, hotel], help: [vet | _] = help}} =
      Trips.look_up_night(%{lat: -30.5, lon: -20.5})

    garage = List.last(help)
    refute Trips.found_on_trip?(trip_now, day, pousada)

    assert Trips.add_found(scope, trip_now, day.id, [pousada, vet]) == {:ok, 2}
    {trip_now, day} = trip_and_day(scope, trip, 1)

    assert [candidate] = day.stay_candidates
    assert candidate.name == "Pousada Teste"
    assert candidate.nights == 1
    assert candidate.pet_policy == "Aceita pets, conforme marcado no OpenStreetMap"

    assert [%Supermarket{name: "Mercado Perto", lat: -30.503, walk_m: nil}] =
             candidate.supermarkets

    assert [contact] = trip_now.contacts

    assert {contact.name, contact.category, contact.lat, contact.open_24h} ==
             {"Vet A", "vet", -30.51, true}

    assert Trips.found_on_trip?(trip_now, day, pousada)
    assert Trips.found_on_trip?(trip_now, day, vet)

    # Run again: only what is not there yet is added, even from an old copy of the trip.
    assert Trips.add_found(scope, trip, day.id, [pousada, vet, hotel, garage]) == {:ok, 2}
    {trip_now, day} = trip_and_day(scope, trip, 1)

    assert Enum.map(day.stay_candidates, & &1.name) |> Enum.sort() == [
             "Hotel Longe",
             "Pousada Teste"
           ]

    assert Enum.map(trip_now.contacts, & &1.name) == ["Vet A", "Oficina Teste"]

    # A stay of several nights gives its length to the candidates found for it.
    {_trip, day2} = trip_and_day(scope, trip, 2)
    {:ok, _} = Trips.add_lodging(scope, day2, lodging_attrs(%{nights: 3}))
    assert Trips.add_found(scope, trip, day2.id, [hotel]) == {:ok, 1}
    {_trip, day2} = trip_and_day(scope, trip, 2)
    assert [%{name: "Hotel Longe", nights: 3}] = day2.stay_candidates
  end

  test "a stay already chosen by hand under the same name counts as there", %{
    scope: scope,
    trip: trip
  } do
    {_trip, day} = trip_and_day(scope, trip, 1)

    {:ok, _} =
      Trips.add_lodging(
        scope,
        day,
        lodging_attrs(%{name: "pousada teste", coordinates: "-30.5012, -20.5"})
      )

    {trip_now, day} = trip_and_day(scope, trip, 1)
    {:ok, %{stays: [pousada | _]}} = Trips.look_up_night(%{lat: -30.5, lon: -20.5})

    assert Trips.found_on_trip?(trip_now, day, pousada)
    assert Trips.add_found(scope, trip, day.id, [pousada]) == {:ok, 0}
  end

  test "only the owner adds, and only to a day of the trip", %{
    scope: scope,
    owner: owner,
    trip: trip
  } do
    {trip_now, day} = trip_and_day(scope, trip, 1)
    {:ok, %{help: [vet | _]}} = Trips.look_up_night(%{lat: -30.5, lon: -20.5})

    {reader, _} = reader_fixture(owner)

    assert Trips.add_found(Scope.for_user(reader), trip_now, day.id, [vet]) ==
             {:error, :forbidden}

    other = trip_fixture(scope)
    {:ok, other_day} = Trips.add_day(scope, other)
    assert Trips.add_found(scope, trip_now, other_day.id, [vet]) == {:error, :not_found}
    assert Trips.get_trip(scope, trip.id).contacts == []
  end
end
