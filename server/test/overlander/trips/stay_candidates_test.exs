defmodule Overlander.Trips.StayCandidatesTest do
  # Candidate stays per night (#120). Made-up places in open ocean only.
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Trip, as: TripContract
  alias Overlander.Trips
  alias Overlander.Trips.{Day, Lodging, StayCandidate, Supermarket}

  setup do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-05-10]})
    for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, owner: owner, trip: trip, days: Trips.get_trip(scope, trip.id).days}
  end

  defp candidate_attrs(attrs \\ %{}),
    do: Map.merge(%{name: "Pousada Teste", coordinates: "-30.5, -20.25"}, attrs)

  defp day(scope, trip, position),
    do: Enum.find(Trips.get_trip(scope, trip.id).days, &(&1.position == position))

  test "keeps what the owner compares, and supermarkets nearby", %{scope: scope, days: [a | _]} do
    assert {:ok, candidate} =
             Trips.add_stay_candidate(
               scope,
               a,
               candidate_attrs(%{
                 nights: "2",
                 address: "Rua Teste, 1",
                 phone: "+00 11 2222",
                 booking_url: " https://www.booking.com/hotel/xx/teste.html ",
                 rating: "8.7",
                 reviews: "120",
                 price_per_night: "250.50",
                 currency: " brl ",
                 pet_policy: "até 10 kg, taxa por noite",
                 parking: "coberto",
                 air_conditioning: "true",
                 centre_km: "1.2",
                 notes: "Quarto térreo",
                 checked_on: "2030-03-01",
                 supermarkets: %{
                   "0" => %{name: "Mercado Teste", coordinates: "-30.501, -20.249", walk_m: "350"}
                 }
               })
             )

    assert %StayCandidate{
             name: "Pousada Teste",
             lat: -30.5,
             lon: -20.25,
             nights: 2,
             booking_url: "https://www.booking.com/hotel/xx/teste.html",
             rating: 8.7,
             reviews: 120,
             currency: "BRL",
             air_conditioning: true,
             centre_km: 1.2,
             checked_on: ~D[2030-03-01],
             favourite: false,
             supermarkets: [
               %Supermarket{name: "Mercado Teste", lat: -30.501, lon: -20.249, walk_m: 350}
             ]
           } = candidate

    assert Decimal.equal?(candidate.price_per_night, Decimal.new("250.50"))

    # Edited, with the supermarket kept as it was and its place shown as text.
    form = Trips.change_stay_candidate(candidate)
    assert [market] = Ecto.Changeset.get_field(form, :supermarkets)
    assert market.coordinates == "-30.501, -20.249"

    assert {:ok, %StayCandidate{favourite: true, name: "Pousada Teste"} = candidate} =
             Trips.update_item(scope, candidate, %{favourite: true})

    assert [%Supermarket{name: "Mercado Teste"}] = candidate.supermarkets
    assert {:ok, _} = Trips.delete_item(scope, candidate)
    assert Trips.get_trip(scope, a.trip_id).days |> hd() |> Map.fetch!(:stay_candidates) == []
  end

  test "refuses what a link, a phone or a place cannot be", %{scope: scope, days: [a | _]} do
    for url <- ["javascript:alert(1)", "data:text/html,x", "ftp://example.com/x", "example.com"] do
      assert {:error, cs} =
               Trips.add_stay_candidate(scope, a, candidate_attrs(%{booking_url: url}))

      assert %{booking_url: ["must be a link starting with https:// or http://"]} = errors_on(cs)
    end

    assert {:error, cs} =
             Trips.add_stay_candidate(
               scope,
               a,
               candidate_attrs(%{
                 phone: "ligar depois",
                 coordinates: "",
                 currency: "reais",
                 rating: "11",
                 reviews: "-1",
                 nights: "0",
                 centre_km: "-2"
               })
             )

    assert %{
             phone: [_],
             lat: [_],
             currency: ["use a 3-letter code, e.g. BRL"],
             rating: [_],
             reviews: [_],
             nights: [_],
             centre_km: [_]
           } = errors_on(cs)

    market = %{name: "Mercado Teste", coordinates: "-30.5, -20.25"}
    six = for i <- 0..5, into: %{}, do: {"#{i}", market}

    assert {:error, cs} =
             Trips.add_stay_candidate(scope, a, candidate_attrs(%{supermarkets: six}))

    assert %{supermarkets: [_]} = errors_on(cs)

    assert {:error, cs} =
             Trips.add_stay_candidate(
               scope,
               a,
               candidate_attrs(%{
                 supermarkets: %{"0" => %{name: "Mercado Teste", coordinates: "x"}}
               })
             )

    assert %{supermarkets: [%{coordinates: [_]}]} = errors_on(cs)
  end

  test "comes with the trip, favourites first, and goes with its day", %{
    scope: scope,
    trip: trip,
    days: [a, b | _]
  } do
    {:ok, plain} = Trips.add_stay_candidate(scope, a, candidate_attrs(%{name: "Hotel Teste"}))
    {:ok, liked} = Trips.add_stay_candidate(scope, a, candidate_attrs(%{favourite: "true"}))
    {:ok, _} = Trips.add_stay_candidate(scope, b, candidate_attrs())

    assert [%Day{stay_candidates: [first, second]}, %Day{stay_candidates: [_]} | _] =
             Trips.get_trip(scope, trip.id).days

    assert {first.id, second.id} == {liked.id, plain.id}

    # With the stay picked from one of them, both go.
    {:ok, stay} = Trips.pick_stay_candidate(scope, plain)
    {:ok, _} = Trips.delete_item(scope, a)
    assert Repo.get(StayCandidate, plain.id) == nil
    assert Repo.get(Lodging, stay.id) == nil
  end

  test "only the owner changes them, and only within their trip", %{
    scope: scope,
    owner: owner,
    trip: trip,
    days: [a | _]
  } do
    {:ok, candidate} = Trips.add_stay_candidate(scope, a, candidate_attrs())
    rscope = Scope.for_user(elem(reader_fixture(owner), 0))

    assert {:error, :forbidden} = Trips.add_stay_candidate(rscope, a, candidate_attrs())
    assert {:error, :forbidden} = Trips.update_item(rscope, candidate, %{favourite: true})
    assert {:error, :forbidden} = Trips.pick_stay_candidate(rscope, candidate)
    assert {:error, :forbidden} = Trips.delete_item(rscope, candidate)

    other = trip_fixture(scope, %{name: "Outra"})
    assert Trips.get_item(other, :stay_candidate, candidate.id) == nil
    assert %StayCandidate{} = Trips.get_item(trip, :stay_candidate, candidate.id)
    assert Repo.get(StayCandidate, candidate.id).favourite == false
    assert day(scope, trip, 1).lodging == nil
  end

  describe "picking a candidate" do
    test "makes it the day's stay; another one picked later replaces it", %{
      scope: scope,
      trip: trip,
      days: [a | _]
    } do
      {:ok, first} =
        Trips.add_stay_candidate(
          scope,
          a,
          candidate_attrs(%{
            nights: "2",
            phone: "+00 11 2222",
            booking_url: "https://example.com/pousada",
            pet_policy: "aceita",
            parking: "na rua"
          })
        )

      {:ok, second} =
        Trips.add_stay_candidate(
          scope,
          a,
          candidate_attrs(%{
            name: "Hotel Teste",
            coordinates: "-31, -21",
            address: "Rua Teste, 2"
          })
        )

      assert {:ok, %Lodging{} = stay} = Trips.pick_stay_candidate(scope, first)

      assert %Lodging{
               name: "Pousada Teste",
               lat: -30.5,
               lon: -20.25,
               nights: 2,
               phone: "+00 11 2222",
               booking_url: "https://example.com/pousada",
               pet_policy: "aceita",
               parking: "na rua"
             } = stay

      assert stay.stay_candidate_id == first.id

      # The owner sets the check-in time of the first place, then picks the other one.
      {:ok, _} = Trips.update_item(scope, stay, %{check_in: "14:00", check_out: "11:00"})
      assert {:ok, replaced} = Trips.pick_stay_candidate(scope, second)

      assert %Lodging{
               name: "Hotel Teste",
               lat: -31.0,
               lon: -21.0,
               nights: 1,
               address: "Rua Teste, 2",
               phone: nil,
               booking_url: nil,
               pet_policy: nil,
               parking: nil,
               check_in: nil,
               check_out: nil
             } = replaced

      assert replaced.id == stay.id
      assert replaced.stay_candidate_id == second.id

      day = day(scope, trip, 1)
      assert length(day.stay_candidates) == 2
      assert day.lodging.name == "Hotel Teste"

      # Edited and picked again, the same place keeps its times.
      {:ok, _} = Trips.update_item(scope, replaced, %{check_in: "15:00"})
      {:ok, second} = Trips.update_item(scope, second, %{nights: "1", phone: "+00 33 4444"})

      assert {:ok, %Lodging{check_in: ~T[15:00:00], phone: "+00 33 4444"}} =
               Trips.pick_stay_candidate(scope, second)

      # Removing the candidate leaves the stay.
      {:ok, _} = Trips.delete_item(scope, second)
      assert %Lodging{name: "Hotel Teste", stay_candidate_id: nil} = day(scope, trip, 1).lodging
    end

    test "a stay edited by hand is no longer its candidate's", %{
      scope: scope,
      trip: trip,
      days: [a | _]
    } do
      {:ok, candidate} = Trips.add_stay_candidate(scope, a, candidate_attrs())
      {:ok, stay} = Trips.pick_stay_candidate(scope, candidate)

      # Times are the stay's own: still the candidate's place.
      {:ok, stay} = Trips.update_item(scope, stay, %{check_in: "14:00", name: "Pousada Teste"})
      assert stay.stay_candidate_id == candidate.id

      {:ok, stay} = Trips.update_item(scope, stay, %{name: "Hotel Teste"})
      assert stay.stay_candidate_id == nil
      assert day(scope, trip, 1).lodging.name == "Hotel Teste"
    end

    test "is refused when it would share a night with another stay", %{
      scope: scope,
      trip: trip,
      days: [a, b, c]
    } do
      {:ok, _} = Trips.add_lodging(scope, a, lodging_attrs(%{name: "Hotel Teste", nights: 2}))
      {:ok, inside} = Trips.add_stay_candidate(scope, b, candidate_attrs())
      {:ok, long} = Trips.add_stay_candidate(scope, c, candidate_attrs(%{nights: "1"}))

      assert {:error, cs} = Trips.pick_stay_candidate(scope, inside)
      assert %{nights: ["overlaps the stay that starts on day 1"]} = errors_on(cs)
      assert day(scope, trip, 2).lodging == nil

      # Two nights from day 3 would reach into a stay on day 4.
      {:ok, d} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_lodging(scope, d, lodging_attrs())
      {:ok, long} = Trips.update_item(scope, long, %{nights: "2"})
      assert {:error, cs} = Trips.pick_stay_candidate(scope, long)
      assert %{nights: ["overlaps the stay that starts on day 4"]} = errors_on(cs)

      # One night fits: checking out on the day the next stay checks in shares no night.
      {:ok, long} = Trips.update_item(scope, long, %{nights: "1"})
      assert {:ok, _} = Trips.pick_stay_candidate(scope, long)
      assert Trips.overlapping_stays(Trips.get_trip(scope, trip.id)) == %{}
    end

    test "leaves the trip export as it was: only the chosen stay goes", %{
      scope: scope,
      trip: trip,
      days: [a | _]
    } do
      {:ok, candidate} = Trips.add_stay_candidate(scope, a, candidate_attrs(%{rating: "9"}))
      {:ok, _} = Trips.add_stay_candidate(scope, a, candidate_attrs(%{name: "Hotel Teste"}))
      {:ok, _} = Trips.pick_stay_candidate(scope, candidate)

      export = Trips.export_trip(Trips.get_trip(scope, trip.id))
      [first | _] = export["trip"]["days"]
      assert first["lodging"]["name"] == "Pousada Teste"
      refute export |> Jason.encode!() |> String.contains?("Hotel Teste")
      assert {:ok, _} = TripContract.validate(export)
    end
  end
end
