defmodule Overlander.TripsTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.TripsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Trips

  alias Overlander.Trips.{
    Contact,
    Day,
    Document,
    Leg,
    Lodging,
    Requirement,
    RoadRoute,
    Stop,
    Traveller,
    Trip
  }

  setup do
    {owner, _} = owner_fixture()
    %{scope: Scope.for_user(owner), owner: owner}
  end

  defp positions(items), do: Enum.map(items, &{&1.title || &1.name, &1.position})

  defp days(scope, trip), do: Trips.get_trip(scope, trip.id).days

  defp created_before(trips, at) do
    ids = Enum.map(trips, & &1.id)
    Repo.update_all(from(t in Trip, where: t.id in ^ids), set: [inserted_at: at])
  end

  describe "trips" do
    test "only the owner reads or changes trips", %{scope: scope, owner: owner} do
      trip = trip_fixture(scope)
      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)

      assert Trips.list_trips(rscope) == []
      assert Trips.get_trip(rscope, trip.id) == nil
      assert {:error, :forbidden} = Trips.create_trip(rscope, %{name: "x", time_zone: "Etc/UTC"})
      assert {:error, :forbidden} = Trips.add_day(rscope, trip)
      assert {:error, :forbidden} = Trips.start_trip(rscope, trip)
    end

    test "rejects unknown time zones and blank names", %{scope: scope} do
      assert {:error, cs} = Trips.create_trip(scope, %{name: " ", time_zone: "Mars/Olympus"})
      assert %{name: [_], time_zone: ["is not a known IANA time zone"]} = errors_on(cs)
    end

    test "starts planned, without a departure date", %{scope: scope} do
      trip = trip_fixture(scope)
      assert trip.state == "planned"
      assert Trip.departs_at(trip) == nil
      assert Trip.day_date(trip, 3) == nil
    end
  end

  describe "departure and day dates (AD-10)" do
    test "the departure is local to the trip's time zone" do
      trip = %Trip{
        departure_date: ~D[2026-07-01],
        departure_time: ~T[08:00:00],
        time_zone: "America/Sao_Paulo"
      }

      assert Trip.departs_at(trip) == ~U[2026-07-01 11:00:00Z]
    end

    test "no time means the start of that local day" do
      trip = %Trip{departure_date: ~D[2026-07-01], time_zone: "America/Sao_Paulo"}
      assert Trip.departs_at(trip) == ~U[2026-07-01 03:00:00Z]
    end

    test "a local time skipped by DST resolves to the first valid instant after it" do
      trip = %Trip{
        departure_date: ~D[2026-03-08],
        departure_time: ~T[02:30:00],
        time_zone: "America/New_York"
      }

      assert Trip.departs_at(trip) == ~U[2026-03-08 07:00:00Z]
    end

    test "a repeated local time resolves to its first occurrence" do
      trip = %Trip{
        departure_date: ~D[2026-11-01],
        departure_time: ~T[01:30:00],
        time_zone: "America/New_York"
      }

      assert Trip.departs_at(trip) == ~U[2026-11-01 05:30:00Z]
    end

    test "moving the departure moves every day", %{scope: scope} do
      trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
      for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
      assert Trip.day_date(trip, 3) == ~D[2026-05-12]

      {:ok, moved} = Trips.update_trip(scope, trip, %{departure_date: ~D[2026-06-01]})

      assert Enum.map(1..3, &Trip.day_date(moved, &1)) == [
               ~D[2026-06-01],
               ~D[2026-06-02],
               ~D[2026-06-03]
             ]
    end
  end

  describe "days, legs and stops" do
    setup %{scope: scope} do
      trip = trip_fixture(scope)
      %{trip: trip}
    end

    test "adding appends in order", %{scope: scope, trip: trip} do
      {:ok, d1} = Trips.add_day(scope, trip, %{title: "A"})
      {:ok, d2} = Trips.add_day(scope, trip, %{title: "B"})
      {:ok, leg} = Trips.add_leg(scope, d1, %{name: "Trecho 1"})
      {:ok, s1} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Início", kind: "start"}))
      {:ok, s2} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Fim", kind: "end"}))

      assert {d1.position, d2.position, s1.position, s2.position} == {1, 2, 1, 2}
      assert {s1.lat, s1.lon} == {-30.5, -20.25}

      [loaded_d1, _] = days(scope, trip)
      assert [%{stops: [%{name: "Início"}, %{name: "Fim"}]}] = loaded_d1.legs
    end

    test "a leg comes with its stops in order, all or nothing, from the owner only", %{
      scope: scope,
      owner: owner,
      trip: trip
    } do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Antes"})

      stops = [
        stop_attrs(%{name: "Ilha Teste", kind: "start"}),
        stop_attrs(%{name: "Boia Teste", kind: "end", coordinates: "-31, -21"})
      ]

      assert {:ok, %Leg{name: "Do link", position: 2}} =
               Trips.add_leg_with_stops(scope, day, %{name: "Do link"}, stops)

      assert [
               _,
               %{stops: [%{name: "Ilha Teste", position: 1}, %{name: "Boia Teste", lat: -31.0}]}
             ] =
               hd(days(scope, trip)).legs

      bad = [stop_attrs(%{name: "Boa"}), stop_attrs(%{name: "Sem lugar", coordinates: ""})]
      assert {:error, cs} = Trips.add_leg_with_stops(scope, day, %{name: "Meio"}, bad)
      assert %{lat: [_]} = errors_on(cs)
      assert {:error, _} = Trips.add_leg_with_stops(scope, day, %{name: ""}, stops)

      {reader, _} = reader_fixture(owner)

      assert {:error, :forbidden} =
               Trips.add_leg_with_stops(Scope.for_user(reader), day, %{name: "x"}, stops)

      assert length(hd(days(scope, trip)).legs) == 2
    end

    test "a day takes a stop without a leg first: one named after the day comes with it", %{
      scope: scope,
      owner: owner,
      trip: trip
    } do
      {:ok, titled} = Trips.add_day(scope, trip, %{title: "Litoral"})
      {:ok, plain} = Trips.add_day(scope, trip)

      assert {:ok, %Stop{name: "Ilha Teste", position: 1}} =
               Trips.add_day_stop(scope, titled, stop_attrs(%{name: "Ilha Teste"}))

      # The next one goes on the same leg.
      assert {:ok, %Stop{position: 2}} =
               Trips.add_day_stop(scope, titled, stop_attrs(%{name: "Boia Teste"}))

      # A stop that fails its checks leaves no empty leg behind.
      assert {:error, cs} = Trips.add_day_stop(scope, plain, stop_attrs(%{coordinates: "longe"}))
      assert %{coordinates: [_]} = errors_on(cs)
      assert hd(tl(days(scope, trip))).legs == []

      {:ok, _} = Trips.add_day_stop(scope, plain, stop_attrs(%{name: "Farol Teste"}))

      # A day with legs takes it on its last one.
      {:ok, _} = Trips.add_leg(scope, plain, %{name: "Depois"})
      {:ok, _} = Trips.add_day_stop(scope, plain, stop_attrs(%{name: "Porto Teste"}))

      assert [
               %{
                 legs: [%{name: "Litoral", stops: [%{name: "Ilha Teste"}, %{name: "Boia Teste"}]}]
               },
               %{
                 legs: [
                   %{name: "Dia 2", stops: [%{name: "Farol Teste"}]},
                   %{name: "Depois", stops: [%{name: "Porto Teste"}]}
                 ]
               }
             ] = days(scope, trip)

      {reader, _} = reader_fixture(owner)

      assert {:error, :forbidden} =
               Trips.add_day_stop(Scope.for_user(reader), titled, stop_attrs())
    end

    test "clearing a trip, leg or stop name on edit is a form error, not a crash", %{
      scope: scope,
      trip: trip
    } do
      {:ok, day} = Trips.add_day(scope, trip, %{title: "A"})
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho 1"})
      {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Início", kind: "start"}))

      for item <- [leg, stop] do
        assert {:error, cs} = Trips.update_item(scope, item, %{name: " "})
        assert %{name: [_]} = errors_on(cs)
      end

      assert {:error, cs} = Trips.update_trip(scope, trip, %{name: ""})
      assert %{name: [_]} = errors_on(cs)

      # An empty time zone falls back to the field's default instead.
      assert {:ok, %Trip{time_zone: "America/Sao_Paulo"}} =
               Trips.update_trip(scope, trip, %{time_zone: ""})
    end

    test "moving renumbers siblings and clamps out-of-range targets", %{scope: scope, trip: trip} do
      for t <- ~w(A B C D), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
      [_a, _b, c, _d] = days(scope, trip)

      assert :ok = Trips.move_item(scope, c, 1)
      assert positions(days(scope, trip)) == [{"C", 1}, {"A", 2}, {"B", 3}, {"D", 4}]

      [c, _a, _b, _d] = days(scope, trip)
      assert :ok = Trips.move_item(scope, c, 99)
      assert positions(days(scope, trip)) == [{"A", 1}, {"B", 2}, {"D", 3}, {"C", 4}]

      [a | _] = days(scope, trip)
      assert :ok = Trips.move_item(scope, a, -5)
      assert positions(days(scope, trip)) |> hd() == {"A", 1}
    end

    test "deleting closes the gap and removes what it held", %{scope: scope, trip: trip} do
      for t <- ~w(A B C), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
      [_a, b, _c] = days(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, b, %{name: "x"})
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs())

      assert {:ok, _} = Trips.delete_item(scope, b)
      assert positions(days(scope, trip)) == [{"A", 1}, {"C", 2}]
      assert Repo.aggregate(Stop, :count) == 0
    end

    test "items from another trip are not found", %{scope: scope, trip: trip} do
      other = trip_fixture(scope, %{name: "Outra"})
      {:ok, day} = Trips.add_day(scope, other)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "x"})
      {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs())

      assert Trips.get_item(trip, :day, day.id) == nil
      assert Trips.get_item(trip, :leg, leg.id) == nil
      assert Trips.get_item(trip, :stop, stop.id) == nil
      assert %Day{} = Trips.get_item(other, :day, day.id)
    end

    test "editing a stop keeps or replaces its coordinates", %{scope: scope, trip: trip} do
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "x"})
      {:ok, stop} = Trips.add_stop(scope, leg, stop_attrs())

      assert {:ok, %Stop{name: "Novo", lat: -30.5}} =
               Trips.update_item(scope, stop, %{name: "Novo"})

      assert {:ok, %Stop{lat: 10.0, lon: 20.0}} =
               Trips.update_item(scope, stop, %{coordinates: "10 20"})

      assert {:error, cs} = Trips.update_item(scope, stop, %{coordinates: "nowhere"})
      assert %{coordinates: [_]} = errors_on(cs)
    end
  end

  describe "border days, lodgings and contacts (AD-01, AD-08)" do
    setup %{scope: scope} do
      trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
      for t <- ~w(A B C D), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
      %{trip: trip, days: days(scope, trip)}
    end

    test "a day is marked as a border day", %{scope: scope, days: [a | _]} do
      refute a.is_border_day

      assert {:ok, %Day{is_border_day: true}} =
               Trips.update_item(scope, a, %{is_border_day: "true"})
    end

    test "a day's driving ends after it starts; either may be blank", %{
      scope: scope,
      days: [a | _]
    } do
      assert {:ok, %Day{drive_start: ~T[08:00:00], drive_end: ~T[17:30:00]} = a} =
               Trips.update_item(scope, a, %{drive_start: "08:00", drive_end: "17:30"})

      assert {:error, changeset} = Trips.update_item(scope, a, %{drive_end: "08:00"})
      assert "must be after the start" in errors_on(changeset).drive_end

      assert {:ok, %Day{drive_start: nil, drive_end: ~T[17:30:00]}} =
               Trips.update_item(scope, a, %{drive_start: ""})
    end

    test "a day has its own time zones, blank meaning the trip's", %{scope: scope, days: [a | _]} do
      assert {:ok, %Day{time_zone: "Pacific/Chatham", end_time_zone: nil} = a} =
               Trips.update_item(scope, a, %{time_zone: " Pacific/Chatham ", end_time_zone: ""})

      assert Day.zones(a, %Trip{time_zone: "Etc/UTC"}) == {"Pacific/Chatham", "Pacific/Chatham"}
      assert Day.zones(%Day{}, %Trip{time_zone: "Etc/UTC"}) == {"Etc/UTC", "Etc/UTC"}

      assert {:error, changeset} =
               Trips.update_item(scope, a, %{time_zone: "Mars/Olympus", end_time_zone: "Nowhere"})

      assert %{
               time_zone: ["is not a known IANA time zone"],
               end_time_zone: ["is not a known IANA time zone"]
             } = errors_on(changeset)
    end

    test "on a day that crosses zones, driving ends after it starts in real time", %{
      scope: scope
    } do
      trip =
        trip_fixture(scope, %{departure_date: ~D[2027-06-10], time_zone: "Pacific/Auckland"})

      # 08:30 in Chatham (UTC+12:45) is 07:45 in Auckland (UTC+12), before the start.
      assert {:error, changeset} =
               Trips.add_day(scope, trip, %{
                 end_time_zone: "Pacific/Chatham",
                 drive_start: "08:00",
                 drive_end: "08:30"
               })

      assert "must be after the start" in errors_on(changeset).drive_end

      # Back west, 07:50 in Auckland is 35 minutes after 08:00 in Chatham.
      assert {:ok, day} =
               Trips.add_day(scope, trip, %{
                 time_zone: "Pacific/Chatham",
                 end_time_zone: "Pacific/Auckland",
                 drive_start: "08:00",
                 drive_end: "07:50"
               })

      assert {:error, changeset} = Trips.update_item(scope, day, %{end_time_zone: ""})
      assert "must be after the start" in errors_on(changeset).drive_end
    end

    test "a departure set across a DST change can turn a crossing day's driving around", %{
      scope: scope
    } do
      {attrs, departure} = dst_crossing_day()
      trip = trip_fixture(scope, %{time_zone: "Pacific/Tarawa"})
      assert {:ok, day} = Trips.add_day(scope, trip, attrs)
      refute Day.ends_before_start?(day, trip)

      {:ok, trip} = Trips.update_trip(scope, trip, %{departure_date: departure})
      assert Day.ends_before_start?(day, trip)

      # Saving it again is refused until its hours change.
      assert {:error, changeset} = Trips.update_item(scope, day, %{title: "Travessia"})
      assert "must be after the start" in errors_on(changeset).drive_end
      refute Day.ends_before_start?(%{day | drive_end: nil}, trip)
    end

    test "a stay checks in on its day and out nights later", %{
      scope: scope,
      trip: trip,
      days: [a | _]
    } do
      assert {:ok, lodging} =
               Trips.add_lodging(scope, a, lodging_attrs(%{nights: "2", check_in: "14:00"}))

      assert %Lodging{nights: 2, check_in: ~T[14:00:00], lat: -30.5} = lodging
      assert [%Day{lodging: %Lodging{name: "Pousada Teste"}} | _] = days(scope, trip)

      assert {:ok, %Lodging{name: "Outra", lat: -30.5}} =
               Trips.update_item(scope, lodging, %{name: "Outra"})

      assert {:ok, _} = Trips.delete_item(scope, lodging)
      assert [%Day{lodging: nil} | _] = days(scope, trip)
    end

    test "clearing a stay's link, phone or name on edit is a form error, not a crash", %{
      scope: scope,
      days: [a | _]
    } do
      {:ok, lodging} =
        Trips.add_lodging(
          scope,
          a,
          lodging_attrs(%{booking_url: "https://reservas.example", phone: "+00 11 2222"})
        )

      assert {:ok, %Lodging{booking_url: nil, phone: nil}} =
               Trips.update_item(scope, lodging, %{booking_url: "", phone: " "})

      assert {:error, cs} = Trips.update_item(scope, lodging, %{name: ""})
      assert %{name: [_]} = errors_on(cs)
    end

    test "check-out comes at least one night after check-in", %{scope: scope, days: [a | _]} do
      for nights <- ["0", "-1", "366", "dois"] do
        assert {:error, cs} = Trips.add_lodging(scope, a, lodging_attrs(%{nights: nights}))
        assert %{nights: [_]} = errors_on(cs), "accepted #{inspect(nights)}"
      end
    end

    test "two stays never share a night", %{scope: scope, days: [a, b, c, d]} do
      {:ok, _} = Trips.add_lodging(scope, a, lodging_attrs(%{nights: 2}))

      assert {:error, cs} = Trips.add_lodging(scope, b, lodging_attrs())
      assert %{nights: ["overlaps the stay that starts on day 1"]} = errors_on(cs)

      # Checking in on the day the other stay checks out is fine.
      assert {:ok, at_c} = Trips.add_lodging(scope, c, lodging_attrs(%{nights: 1}))
      {:ok, _} = Trips.add_lodging(scope, d, lodging_attrs())

      # Stretching the stay on day 3 over day 4 is refused too.
      assert {:error, cs} = Trips.update_item(scope, at_c, %{nights: 2})
      assert %{nights: ["overlaps the stay that starts on day 4"]} = errors_on(cs)
    end

    test "moving days can create an overlap; the trip shows it", %{
      scope: scope,
      trip: trip,
      days: [a, b, c, _]
    } do
      {:ok, _} = Trips.add_lodging(scope, a, lodging_attrs(%{nights: 2}))
      {:ok, _} = Trips.add_lodging(scope, c, lodging_attrs())
      assert Trips.overlapping_stays(Trips.get_trip(scope, trip.id)) == %{}

      # C moves to day 2, inside A's two nights.
      :ok = Trips.move_item(scope, b, 4)
      assert Trips.overlapping_stays(Trips.get_trip(scope, trip.id)) == %{c.id => 1}
    end

    test "booking links are web addresses; phones are digits", %{scope: scope, days: [a | _]} do
      for url <- ["javascript:alert(1)", "reserva teste", "https://", "ftp://example.com/x"] do
        assert {:error, cs} = Trips.add_lodging(scope, a, lodging_attrs(%{booking_url: url}))
        assert %{booking_url: [_]} = errors_on(cs), "accepted #{inspect(url)}"
      end

      assert {:error, cs} = Trips.add_lodging(scope, a, lodging_attrs(%{phone: "ligar depois"}))
      assert %{phone: [_]} = errors_on(cs)

      assert {:error, cs} = Trips.add_lodging(scope, a, lodging_attrs(%{coordinates: ""}))
      assert %{lat: [_]} = errors_on(cs)

      assert {:ok, %Lodging{booking_url: "https://reservas.example.com/x"}} =
               Trips.add_lodging(
                 scope,
                 a,
                 lodging_attrs(%{
                   booking_url: " https://reservas.example.com/x ",
                   phone: "+00 (00) 0000-0000"
                 })
               )
    end

    test "contacts are added, edited and removed", %{scope: scope, trip: trip} do
      assert {:ok, contact} =
               Trips.add_contact(scope, trip, %{
                 name: "Pessoa Teste",
                 category: "vet",
                 phone: "+00 0000"
               })

      assert {:ok, %Contact{city: "Cidade Teste"}} =
               Trips.update_item(scope, contact, %{city: "Cidade Teste"})

      assert {:error, cs} = Trips.add_contact(scope, trip, %{name: " ", category: "dentist"})
      assert %{name: [_], category: [_]} = errors_on(cs)

      assert [%Contact{name: "Pessoa Teste"}] = Trips.get_trip(scope, trip.id).contacts
      assert {:error, cs} = Trips.update_item(scope, contact, %{name: "", phone: ""})
      assert %{name: [_]} = errors_on(cs)
      assert {:ok, _} = Trips.delete_item(scope, contact)
      assert Trips.get_trip(scope, trip.id).contacts == []
    end

    test "a contact may have a place and be open 24 h; clearing the place removes it", %{
      scope: scope,
      trip: trip
    } do
      assert {:ok, %Contact{lat: nil, lon: nil, open_24h: false} = contact} =
               Trips.add_contact(scope, trip, %{name: "Hospital Teste", category: "hospital"})

      assert {:ok, %Contact{lat: -30.5, lon: -20.25, open_24h: true} = contact} =
               Trips.update_item(scope, contact, %{coordinates: "-30.5, -20.25", open_24h: "true"})

      assert Trips.change_contact(contact).data.coordinates == "-30.5, -20.25"

      assert {:error, cs} = Trips.update_item(scope, contact, %{coordinates: "mar aberto"})
      assert %{coordinates: [_]} = errors_on(cs)

      assert {:ok, %Contact{lat: nil, lon: nil}} =
               Trips.update_item(scope, contact, %{coordinates: ""})

      assert {:ok, %Contact{category: "charger"}} =
               Trips.add_contact(scope, trip, %{name: "Carregador Teste", category: "charger"})
    end

    test "only the owner changes them; another trip's are not found", %{
      scope: scope,
      owner: owner,
      trip: trip,
      days: [a | _]
    } do
      {:ok, lodging} = Trips.add_lodging(scope, a, lodging_attrs())
      {:ok, contact} = Trips.add_contact(scope, trip, %{name: "Pessoa Teste", category: "other"})
      {reader, _} = reader_fixture(owner)
      rscope = Scope.for_user(reader)

      assert {:error, :forbidden} = Trips.add_lodging(rscope, a, lodging_attrs())
      assert {:error, :forbidden} = Trips.add_contact(rscope, trip, %{})
      assert {:error, :forbidden} = Trips.update_item(rscope, lodging, %{name: "x"})
      assert {:error, :forbidden} = Trips.delete_item(rscope, contact)

      other = trip_fixture(scope, %{name: "Outra"})
      assert Trips.get_item(other, :lodging, lodging.id) == nil
      assert Trips.get_item(other, :contact, contact.id) == nil
      assert %Lodging{} = Trips.get_item(trip, :lodging, lodging.id)
    end
  end

  describe "documents and what border days require" do
    setup %{scope: scope} do
      trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
      for t <- ~w(A B C D), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
      [a, b, c, d] = days(scope, trip)
      {:ok, d} = Trips.update_item(scope, d, %{is_border_day: true})
      %{trip: trip, days: [a, b, c, d]}
    end

    defp reload(scope, trip), do: Trips.get_trip(scope, trip.id)

    test "documents are added, edited and removed", %{scope: scope, trip: trip} do
      assert {:ok, document} =
               Trips.add_document(
                 scope,
                 trip,
                 document_attrs(%{valid_until: "2030-01-31", physical_location: "Pasta azul"})
               )

      assert %Document{owner: "person", kind: "Passaporte", valid_until: ~D[2030-01-31]} =
               document

      assert {:ok, %Document{owner: "pet", owner_name: nil}} =
               Trips.update_item(scope, document, %{owner: "pet", owner_name: ""})

      assert {:error, cs} = Trips.add_document(scope, trip, %{kind: " ", owner: "boat"})
      assert %{kind: [_], owner: [_]} = errors_on(cs)
      assert {:error, cs} = Trips.update_item(scope, document, %{kind: ""})
      assert %{kind: [_]} = errors_on(cs)

      assert [%Document{physical_location: "Pasta azul"}] = reload(scope, trip).documents
      assert {:ok, _} = Trips.delete_item(scope, document)
      assert reload(scope, trip).documents == []
    end

    test "only border days require documents, and a day keeps its mark while it does", %{
      scope: scope,
      trip: trip,
      days: [a, _, _, d]
    } do
      assert {:error, cs} = Trips.add_requirement(scope, a, %{document_kind: "Passaporte"})
      assert %{document_kind: ["only a border day requires documents"]} = errors_on(cs)

      assert {:ok, requirement} =
               Trips.add_requirement(scope, d, %{document_kind: " Passaporte "})

      assert requirement.document_kind == "Passaporte"

      assert {:error, cs} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})
      assert %{document_kind: ["this day already requires it"]} = errors_on(cs)

      assert {:error, cs} = Trips.update_item(scope, d, %{is_border_day: false})
      assert %{is_border_day: ["remove the documents this day requires first"]} = errors_on(cs)
      assert {:ok, _} = Trips.update_item(scope, d, %{title: "Fronteira"})

      assert {:ok, _} = Trips.delete_item(scope, requirement)

      assert {:ok, %Day{is_border_day: false}} =
               Trips.update_item(scope, d, %{is_border_day: false})

      assert Enum.all?(reload(scope, trip).days, &(&1.requirements == []))
    end

    test "a document cannot expire before a border day that requires its kind", %{
      scope: scope,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})

      # Day 4 is 2026-05-13.
      assert {:error, cs} =
               Trips.add_document(scope, trip, document_attrs(%{valid_until: "2026-05-12"}))

      assert %{valid_until: ["expires before day 4, a border day that requires it"]} =
               errors_on(cs)

      assert {:ok, document} =
               Trips.add_document(scope, trip, document_attrs(%{valid_until: "2026-05-13"}))

      assert {:error, _} = Trips.update_item(scope, document, %{valid_until: "2026-05-01"})
      assert {:ok, _} = Trips.update_item(scope, document, %{valid_until: nil})

      # Another kind, or no departure date, has nothing to expire before.
      assert {:ok, _} =
               Trips.add_document(
                 scope,
                 trip,
                 document_attrs(%{kind: "Seguro", valid_until: "2026-05-01"})
               )

      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: nil})

      assert {:ok, _} =
               Trips.add_document(scope, trip, document_attrs(%{valid_until: "2026-05-01"}))
    end

    test "the trip shows kinds with no document and documents that now expire too early", %{
      scope: scope,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Seguro"})
      {:ok, ok} = Trips.add_document(scope, trip, document_attrs(%{valid_until: "2026-05-13"}))

      {:ok, _} =
        Trips.add_document(scope, trip, document_attrs(%{owner_name: "Outra", valid_until: nil}))

      assert Trips.uncovered_requirements(reload(scope, trip)) == %{
               d.id => [{:missing, "Seguro"}]
             }

      # Moving the departure one day later leaves the first passport short.
      {:ok, _} = Trips.update_trip(scope, trip, %{departure_date: ~D[2026-05-11]})

      gaps = Trips.uncovered_requirements(reload(scope, trip))
      assert [{:expires, %Document{id: id}}, {:missing, "Seguro"}] = gaps[d.id]
      assert id == ok.id
    end

    test "travellers are listed and removed; type and name do not repeat", %{
      scope: scope,
      owner: owner,
      trip: trip
    } do
      assert {:ok, %Traveller{type: "person", name: "Pessoa Teste"} = traveller} =
               Trips.add_traveller(scope, trip, %{type: "person", name: " Pessoa Teste "})

      assert {:error, cs} =
               Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Teste"})

      assert %{name: ["is already on the list"]} = errors_on(cs)
      assert {:ok, _} = Trips.add_traveller(scope, trip, %{type: "pet", name: "Pessoa Teste"})
      assert {:error, cs} = Trips.add_traveller(scope, trip, %{type: "boat", name: " "})
      assert %{type: [_], name: [_]} = errors_on(cs)

      rscope = Scope.for_user(elem(reader_fixture(owner), 0))
      assert {:error, :forbidden} = Trips.add_traveller(rscope, trip, %{type: "car", name: "X"})
      assert {:error, :forbidden} = Trips.delete_item(rscope, traveller)

      assert Trips.get_item(trip_fixture(scope, %{name: "Outra"}), :traveller, traveller.id) ==
               nil

      assert [%{name: "Pessoa Teste", type: "person"}, %{type: "pet"}] =
               reload(scope, trip).travellers

      assert {:ok, _} = Trips.delete_item(scope, traveller)
      assert [%{type: "pet"}] = reload(scope, trip).travellers
    end

    test "a border day shows each traveller who lacks a document of a kind it requires", %{
      scope: scope,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})
      {:ok, _} = Trips.add_document(scope, trip, document_attrs())
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Teste"})
      {:ok, dois} = Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Dois"})
      # Passports are held by persons: the pet is not asked for one.
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "pet", name: "Pet Teste"})

      assert [{:lacks, "Passaporte", %Traveller{id: id}}] =
               Trips.uncovered_requirements(reload(scope, trip))[d.id]

      assert id == dois.id

      # A passport for someone not on the list covers no one.
      {:ok, other} = Trips.add_document(scope, trip, document_attrs(%{owner_name: "Outra"}))

      assert [{:lacks, _, %{name: "Pessoa Dois"}}] =
               Trips.uncovered_requirements(reload(scope, trip))[d.id]

      {:ok, _} = Trips.update_item(scope, other, %{owner_name: "Pessoa Dois", valid_until: nil})
      assert Trips.uncovered_requirements(reload(scope, trip)) == %{}

      # A kind with no document at all is still missing as a whole.
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Seguro"})

      assert %{d.id => [{:missing, "Seguro"}]} ==
               Trips.uncovered_requirements(reload(scope, trip))
    end

    test "a document with no holder's name is the traveller's who is alone of their type", %{
      scope: scope,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Seguro"})
      {:ok, _} = Trips.add_document(scope, trip, %{owner: "car", kind: "Seguro"})
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "car", name: "Carro Teste"})
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Teste"})
      assert Trips.uncovered_requirements(reload(scope, trip)) == %{}

      # With two cars it can be either, so neither has it.
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "car", name: "Carro Dois"})

      assert [
               {:lacks, "Seguro", %{name: "Carro Teste"}},
               {:lacks, "Seguro", %{name: "Carro Dois"}}
             ] =
               Trips.uncovered_requirements(reload(scope, trip))[d.id]
    end

    test "a traveller whose document expires before the day is shown once, by the document", %{
      scope: scope,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Teste"})

      {:ok, passport} =
        Trips.add_document(scope, trip, document_attrs(%{valid_until: "2026-05-12"}))

      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})

      assert [{:expires, %Document{id: id}}] =
               Trips.uncovered_requirements(reload(scope, trip))[d.id]

      assert id == passport.id
    end

    test "the health board lists border days ahead that lack documents", %{
      scope: scope,
      owner: owner,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})

      assert [{%{id: trip_id}, 4, [{:missing, "Passaporte"}]}] =
               Trips.document_gaps(scope, ~U[2026-05-13 23:59:00Z])

      assert trip_id == trip.id
      # Day 4 has passed.
      assert Trips.document_gaps(scope, ~U[2026-05-14 00:00:00Z]) == []

      {reader, _} = reader_fixture(owner)
      assert Trips.document_gaps(Scope.for_user(reader), ~U[2026-05-01 00:00:00Z]) == []

      {:ok, _} = Trips.add_document(scope, trip, document_attrs())
      assert Trips.document_gaps(scope, ~U[2026-05-01 00:00:00Z]) == []

      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Dois"})

      assert [{_, 4, [{:lacks, "Passaporte", %{name: "Pessoa Dois"}}]}] =
               Trips.document_gaps(scope, ~U[2026-05-01 00:00:00Z])
    end

    test "a border day has passed once its date is over in the zone it ends in", %{
      scope: scope,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})
      # Day 4 (2026-05-13) ends in Chatham, UTC+12:45 in May.
      {:ok, _} = Trips.update_item(scope, d, %{end_time_zone: "Pacific/Chatham"})

      assert [{_, 4, _}] = Trips.document_gaps(scope, ~U[2026-05-13 11:14:00Z])
      assert Trips.document_gaps(scope, ~U[2026-05-13 11:15:00Z]) == []
    end

    test "a finished trip or one with every document in place is not listed", %{
      scope: scope,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, _} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})
      {:ok, trip} = Trips.start_trip(scope, trip)
      assert [_] = Trips.document_gaps(scope, ~U[2026-05-01 00:00:00Z])
      {:ok, _} = Trips.finish_trip(scope, trip)
      assert Trips.document_gaps(scope, ~U[2026-05-01 00:00:00Z]) == []
    end

    test "only the owner changes them; another trip's are not found", %{
      scope: scope,
      owner: owner,
      trip: trip,
      days: [_, _, _, d]
    } do
      {:ok, document} = Trips.add_document(scope, trip, document_attrs())
      {:ok, requirement} = Trips.add_requirement(scope, d, %{document_kind: "Passaporte"})
      rscope = Scope.for_user(elem(reader_fixture(owner), 0))

      assert {:error, :forbidden} = Trips.add_document(rscope, trip, document_attrs())
      assert {:error, :forbidden} = Trips.add_requirement(rscope, d, %{document_kind: "X"})
      assert {:error, :forbidden} = Trips.update_item(rscope, document, %{kind: "X"})
      assert {:error, :forbidden} = Trips.delete_item(rscope, requirement)

      other = trip_fixture(scope, %{name: "Outra"})
      assert Trips.get_item(other, :document, document.id) == nil
      assert Trips.get_item(other, :requirement, requirement.id) == nil
      assert %Requirement{} = Trips.get_item(trip, :requirement, requirement.id)
    end
  end

  describe "coordinates" do
    test "parses the formats map apps copy" do
      assert Stop.parse_coordinates("-12.5, -45.25") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates("-12.5,-45.25") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates(" -12.5 -45.25 ") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates("-12.5; -45.25") == {:ok, {-12.5, -45.25}}
      assert Stop.parse_coordinates("12, 45") == {:ok, {12.0, 45.0}}
    end

    test "rejects anything else" do
      for bad <- ["", "1", "1, 2, 3", "91, 0", "0, 181", "a, b", "1.2.3, 4", "12,5, 45,25"] do
        assert Stop.parse_coordinates(bad) == :error, "accepted #{inspect(bad)}"
      end
    end
  end

  describe "state (AD-11)" do
    test "start then finish, each only once", %{scope: scope} do
      trip = trip_fixture(scope)
      now = ~U[2026-06-01 10:00:00Z]

      assert {:error, :invalid_state} = Trips.finish_trip(scope, trip, now)

      assert {:ok, %Trip{state: "in_progress", started_at: ^now}} =
               Trips.start_trip(scope, trip, now)

      assert {:error, :invalid_state} = Trips.start_trip(scope, trip, now)
      assert {:ok, %Trip{state: "finished"}} = Trips.finish_trip(scope, trip, now)
    end

    test "start_due_trips starts only planned trips whose departure has passed", %{scope: scope} do
      due =
        trip_fixture(scope, %{
          name: "due",
          departure_date: ~D[2026-06-01],
          departure_time: ~T[08:00:00]
        })

      later = trip_fixture(scope, %{name: "later", departure_date: ~D[2026-06-02]})
      _undated = trip_fixture(scope, %{name: "undated"})
      created_before([due, later], ~U[2026-05-01 00:00:00Z])

      assert [%Trip{id: id}] = Trips.start_due_trips(~U[2026-06-01 08:00:00Z])
      assert id == due.id
      assert Trips.get_trip(scope, later.id).state == "planned"
      assert Trips.start_due_trips(~U[2026-06-01 09:00:00Z]) == []
    end

    test "start_due_trips leaves a trip whose departure had passed when it was created", %{
      scope: scope
    } do
      trip = trip_fixture(scope, %{departure_date: ~D[2026-06-01]})
      created_before([trip], ~U[2026-06-05 00:00:00Z])

      assert Trips.start_due_trips(~U[2026-06-10 00:00:00Z]) == []
    end
  end

  describe "export and import (AD-07)" do
    defp built_trip(scope) do
      trip =
        trip_fixture(scope, %{
          departure_date: ~D[2026-05-10],
          departure_time: ~T[07:30:00]
        })

      {:ok, day1} =
        Trips.add_day(scope, trip, %{
          title: "A",
          notes: "Nota",
          drive_start: "08:00",
          drive_end: "17:30"
        })

      {:ok, day2} = Trips.add_day(scope, trip, %{is_border_day: true})
      {:ok, _} = Trips.add_lodging(scope, day1, lodging_attrs(%{check_out: "11:00"}))

      {:ok, _} =
        Trips.add_lodging(
          scope,
          day2,
          lodging_attrs(%{name: "Hotel Teste", nights: 3, booking_url: "https://example.com/r"})
        )

      {:ok, _} =
        Trips.add_contact(scope, trip, %{name: "Pessoa Teste", category: "vet", phone: "+00 0000"})

      {:ok, _} =
        Trips.add_contact(scope, trip, %{
          name: "Hospital Teste",
          category: "hospital",
          coordinates: "-31, -21",
          open_24h: true
        })

      # The car is the only one, so its insurance needs no holder's name.
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "person", name: "Pessoa Teste"})
      {:ok, _} = Trips.add_traveller(scope, trip, %{type: "car", name: "Carro Teste"})

      # The insurance expires before day 2, which requires it only afterwards:
      # the editor flags it, and the export still imports back.
      {:ok, _} =
        Trips.add_document(
          scope,
          trip,
          document_attrs(%{valid_until: "2030-01-31", physical_location: "Pasta azul"})
        )

      {:ok, _} =
        Trips.add_document(scope, trip, %{owner: "car", kind: "Seguro", valid_until: "2026-05-10"})

      {:ok, _} = Trips.add_requirement(scope, day2, %{document_kind: "Passaporte"})
      {:ok, _} = Trips.add_requirement(scope, day2, %{document_kind: "Seguro"})

      {:ok, leg} = Trips.add_leg(scope, day1, %{name: "Trecho"})
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "X", notes: "Obs"}))
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Y", coordinates: "-31, -21"}))
      {:ok, _} = Trips.start_trip(scope, trip, ~U[2026-05-10 07:30:00Z])
      Trips.get_trip(scope, trip.id)
    end

    defp without_state(export),
      do: Map.update!(export, "trip", &Map.drop(&1, ~w(state started_at finished_at)))

    defp export_of(trip, changes),
      do: Map.update!(Trips.export_trip(trip), "trip", changes)

    test "an exported trip imports as a new trip with the same content", %{scope: scope} do
      trip = built_trip(scope)
      export = Trips.export_trip(trip)

      assert {:ok, imported} = Trips.import_trip(scope, export)
      assert imported.id != trip.id
      assert without_state(Trips.export_trip(imported)) == without_state(export)

      assert [%{title: "A", legs: [%{stops: [%{name: "X", lat: -30.5}, %{name: "Y"}]}]}, _] =
               imported.days

      assert [%{drive_start: ~T[08:00:00], drive_end: ~T[17:30:00]}, %{drive_start: nil}] =
               imported.days

      assert [
               %{lodging: %{check_out: ~T[11:00:00]}},
               %{is_border_day: true, lodging: %{nights: 3}}
             ] =
               imported.days

      assert [
               %{name: "Pessoa Teste", category: "vet", lat: nil, open_24h: false},
               %{category: "hospital", lat: -31.0, lon: -21.0, open_24h: true}
             ] = imported.contacts

      assert [%{type: "person", name: "Pessoa Teste"}, %{type: "car"}] = imported.travellers

      assert [%{kind: "Passaporte", valid_until: ~D[2030-01-31]}, %{owner: "car"}] =
               imported.documents

      assert [%{requirements: []}, %{requirements: [%{document_kind: "Passaporte"}, _]}] =
               imported.days

      assert [[{:expires, %{kind: "Seguro"}}]] =
               Map.values(Trips.uncovered_requirements(imported))

      assert %Trip{state: "planned", started_at: nil, finished_at: nil} = imported
    end

    test "an imported trip whose departure has passed waits for the owner to start it", %{
      scope: scope
    } do
      export = scope |> built_trip() |> Trips.export_trip()
      assert {:ok, imported} = Trips.import_trip(scope, export)

      assert Trips.start_due_trips() == []
      assert Trips.get_trip(scope, imported.id).state == "planned"
    end

    test "only the owner imports", %{scope: scope, owner: owner} do
      {reader, _} = reader_fixture(owner)
      export = Trips.export_trip(built_trip(scope))
      assert {:error, :forbidden} = Trips.import_trip(Scope.for_user(reader), export)
    end

    test "a field the database refuses stores nothing at all", %{scope: scope} do
      export =
        export_of(built_trip(scope), fn data ->
          put_in(
            data,
            ["days", Access.at(0), "legs", Access.at(0), "stops", Access.at(1), "name"],
            String.duplicate("x", 121)
          )
        end)

      trips_before = length(Trips.list_trips(scope))

      assert {:error, ["#/trip/days/0/legs/0/stops/1/name: should be at most 120 character(s)"]} =
               Trips.import_trip(scope, export)

      assert length(Trips.list_trips(scope)) == trips_before
      assert Repo.aggregate(Stop, :count) == 2
    end

    test "refuses an unknown time zone", %{scope: scope} do
      export = export_of(built_trip(scope), &Map.put(&1, "time_zone", "Mars/Olympus"))

      assert {:error, ["#/trip/time_zone: is not a known IANA time zone"]} =
               Trips.import_trip(scope, export)
    end

    test "refuses sections this server does not store yet, accepts them empty", %{scope: scope} do
      trip = built_trip(scope)

      with_templates =
        export_of(
          trip,
          &Map.put(&1, "checklist_templates", [
            %{"name" => "Fronteira", "applies_to" => "border_day", "items" => []}
          ])
        )

      assert {:error,
              [
                "#/trip/checklist_templates/0/applies_to: this server imports only the before_departure list; the daily lists come from its own templates"
              ]} = Trips.import_trip(scope, with_templates)

      with_params = export_of(trip, &Map.put(&1, "alert_params", %{"fuel_low" => %{}}))

      assert {:error, ["#/trip/alert_params: this server does not store it yet"]} =
               Trips.import_trip(scope, with_params)

      empty =
        export_of(trip, &Map.merge(&1, %{"checklist_templates" => [], "alert_params" => %{}}))

      assert {:ok, _} = Trips.import_trip(scope, empty)
    end

    test "refuses requirements on a day that is not a border day, or twice on one", %{
      scope: scope
    } do
      trip = built_trip(scope)

      not_border =
        export_of(trip, fn data ->
          Map.update!(data, "requirements", &[%{"day" => 1, "document_kind" => "CNH"} | &1])
        end)

      assert {:error, ["#/trip/requirements/0/day: day 1 is not a border day"]} =
               Trips.import_trip(scope, not_border)

      no_such_day =
        export_of(trip, &Map.put(&1, "requirements", [%{"day" => 9, "document_kind" => "CNH"}]))

      assert {:error, ["#/trip/requirements/0/day: day 9 is not a border day"]} =
               Trips.import_trip(scope, no_such_day)

      twice =
        export_of(trip, fn data ->
          Map.update!(data, "requirements", &[%{"day" => 2, "document_kind" => "Seguro"} | &1])
        end)

      assert {:error, [_]} = Trips.import_trip(scope, twice)
      assert length(Trips.list_trips(scope)) == 1
      assert Repo.aggregate(Requirement, :count) == 2
    end

    test "refuses stays that share a night, and links that are not web addresses", %{scope: scope} do
      trip = built_trip(scope)

      overlapping =
        export_of(trip, &put_in(&1, ["days", Access.at(0), "lodging", "nights"], 2))

      assert {:error, ["#/trip/days/1/lodging/nights: overlaps the stay that starts on day 1"]} =
               Trips.import_trip(scope, overlapping)

      bad_link =
        export_of(
          trip,
          &put_in(&1, ["days", Access.at(1), "lodging", "booking_url"], "javascript:alert(1)")
        )

      assert {:error,
              [
                "#/trip/days/1/lodging/booking_url: must be a link starting with https:// or http://"
              ]} =
               Trips.import_trip(scope, bad_link)

      assert length(Trips.list_trips(scope)) == 1
    end

    test "refuses a day whose driving ends before it starts", %{scope: scope} do
      backwards =
        scope
        |> built_trip()
        |> export_of(&put_in(&1, ["days", Access.at(0), "drive_end"], "07:00"))

      assert {:error, ["#/trip/days/0/drive_end: must be after the start"]} =
               Trips.import_trip(scope, backwards)

      assert length(Trips.list_trips(scope)) == 1
    end

    test "carries each day's time zones and still reads a 0.3.0 file", %{scope: scope} do
      export =
        scope
        |> built_trip()
        |> export_of(
          &update_in(&1, ["days", Access.at(0)], fn day ->
            Map.merge(day, %{"time_zone" => "Pacific/Chatham", "end_time_zone" => "Etc/UTC"})
          end)
        )

      assert {:ok, imported} = Trips.import_trip(scope, export)

      assert [%{time_zone: "Pacific/Chatham", end_time_zone: "Etc/UTC"}, %{time_zone: nil}] =
               imported.days

      assert without_state(Trips.export_trip(imported)) == without_state(export)

      # A file from before day time zones: every day in the trip's.
      old =
        scope
        |> built_trip()
        |> Trips.export_trip()
        |> Map.put("schema_version", "0.3.0")

      assert {:ok, imported} = Trips.import_trip(scope, old)
      assert [%{time_zone: nil, end_time_zone: nil}, %{time_zone: nil}] = imported.days
      refute Map.has_key?(hd(Trips.export_trip(imported)["trip"]["days"]), "time_zone")
    end

    test "carries contact places and still reads a 0.5.0 file, whose contacts have none", %{
      scope: scope
    } do
      export = scope |> built_trip() |> Trips.export_trip()

      assert [
               %{"category" => "vet"} = vet,
               %{"location" => %{"lat" => -31.0, "lon" => -21.0}, "open_24h" => true}
             ] = export["trip"]["contacts"]

      refute Map.has_key?(vet, "location") or Map.has_key?(vet, "open_24h")

      old =
        export
        |> Map.put("schema_version", "0.5.0")
        |> Map.update!("trip", fn data ->
          Map.update!(data, "contacts", fn contacts ->
            Enum.map(contacts, &Map.drop(&1, ~w(location open_24h)))
          end)
        end)

      assert {:ok, imported} = Trips.import_trip(scope, old)
      assert [%{lat: nil, open_24h: false}, %{lat: nil, open_24h: false}] = imported.contacts
    end

    test "carries a pet shop contact and still reads a 0.8.0 file, which has none", %{
      scope: scope
    } do
      trip = built_trip(scope)

      {:ok, _} =
        Trips.add_contact(scope, trip, %{
          name: "Pet Shop Teste",
          category: "pet_shop",
          coordinates: "-31.5, -21.5"
        })

      export = Trips.export_trip(Trips.get_trip(scope, trip.id))
      assert %{"category" => "pet_shop"} = List.last(export["trip"]["contacts"])
      assert {:ok, imported} = Trips.import_trip(scope, export)
      assert %{category: "pet_shop", lat: -31.5} = List.last(imported.contacts)

      old =
        Map.update!(export, "trip", fn data ->
          Map.update!(data, "contacts", &Enum.reject(&1, fn c -> c["category"] == "pet_shop" end))
        end)

      assert {:ok, imported} = Trips.import_trip(scope, Map.put(old, "schema_version", "0.8.0"))
      refute Enum.any?(imported.contacts, &(&1.category == "pet_shop"))
    end

    test "carries the travellers and still reads a 0.4.0 file, where any document meets a kind",
         %{scope: scope} do
      export = scope |> built_trip() |> Trips.export_trip()
      assert export["schema_version"] == "0.10.0"

      assert [%{"type" => "person", "name" => "Pessoa Teste"}, %{"type" => "car"}] =
               export["trip"]["travellers"]

      with_dois =
        Map.update!(export, "trip", fn data ->
          Map.update!(
            data,
            "travellers",
            &(&1 ++ [%{"type" => "person", "name" => "Pessoa Dois"}])
          )
        end)

      assert {:ok, imported} = Trips.import_trip(scope, with_dois)

      assert [[{:lacks, "Passaporte", %{name: "Pessoa Dois"}}, {:expires, %{kind: "Seguro"}}]] =
               Map.values(Trips.uncovered_requirements(imported))

      old =
        with_dois
        |> Map.put("schema_version", "0.4.0")
        |> Map.update!("trip", &Map.delete(&1, "travellers"))

      assert {:ok, imported} = Trips.import_trip(scope, old)
      assert imported.travellers == []

      assert [[{:expires, %{kind: "Seguro"}}]] =
               Map.values(Trips.uncovered_requirements(imported))

      twice =
        Map.update!(export, "trip", fn data ->
          Map.update!(data, "travellers", &(&1 ++ [hd(&1)]))
        end)

      trips_before = length(Trips.list_trips(scope))

      assert {:error, ["#/trip/travellers/2/name: is already on the list"]} =
               Trips.import_trip(scope, twice)

      assert length(Trips.list_trips(scope)) == trips_before
    end

    test "refuses an unknown day time zone, and a crossing day that ends before it starts", %{
      scope: scope
    } do
      trip = built_trip(scope)

      unknown = export_of(trip, &put_in(&1, ["days", Access.at(1), "time_zone"], "Mars/Olympus"))

      assert {:error, ["#/trip/days/1/time_zone: is not a known IANA time zone"]} =
               Trips.import_trip(scope, unknown)

      # 17:30 in Chatham is 04:45 UTC, before 08:00 UTC.
      backwards =
        export_of(trip, &put_in(&1, ["days", Access.at(0), "end_time_zone"], "Pacific/Chatham"))

      assert {:error, ["#/trip/days/0/drive_end: must be after the start"]} =
               Trips.import_trip(scope, backwards)

      assert length(Trips.list_trips(scope)) == 1
    end

    test "refuses days that are not numbered 1, 2, 3... in order", %{scope: scope} do
      export =
        export_of(built_trip(scope), &Map.update!(&1, "days", fn days -> Enum.reverse(days) end))

      assert {:error, [_, _]} = Trips.import_trip(scope, export)
    end

    test "refuses what is not a JSON object", %{scope: scope} do
      assert {:error, ["#: must be a JSON object"]} = Trips.import_trip(scope, [])
    end
  end

  describe "nearest help (#117)" do
    @now ~U[2026-06-10 12:00:00Z]

    # Made-up places in open ocean. The phone is 0.1° of latitude (about
    # 11 km) from the near hospital; today's stop sits on the far one.
    setup %{scope: scope} do
      trip = trip_fixture(scope, %{departure_date: ~D[2026-06-10]})
      {:ok, day} = Trips.add_day(scope, trip)
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.5, -20.25"}))

      add = fn attrs ->
        {:ok, contact} = Trips.add_contact(scope, trip, attrs)
        contact
      end

      far = add.(%{name: "Hospital Longe", category: "hospital", coordinates: "-30.5, -20.25"})
      near = add.(%{name: "Hospital Perto", category: "hospital", coordinates: "-31.1, -21"})
      no_city = add.(%{name: "Veterinário Sem Cidade", category: "vet"})
      city_b = add.(%{name: "Veterinário B", category: "vet", city: "Cidade B"})
      city_a = add.(%{name: "Veterinário A", category: "vet", city: "Cidade A"})

      %{
        trip: Trips.get_trip(scope, trip.id),
        far: far,
        near: near,
        unplaced: [city_a, city_b, no_city]
      }
    end

    defp phone_at(ts) do
      {:ok, :inserted, _} =
        Overlander.Telemetry.ingest(
          Overlander.EnvelopeFixtures.envelope(%{
            "source" => "iphone",
            "type" => "iphone.location",
            "ts" => DateTime.to_iso8601(ts),
            "data" => %{"lat" => -31.0, "lon" => -21.0}
          })
        )
    end

    defp ids(help), do: Enum.map(help.contacts, fn {contact, _km} -> contact.id end)

    test "measures from a recent phone position, nearest first, unplaced last by city", %{
      trip: trip,
      far: far,
      near: near,
      unplaced: unplaced
    } do
      phone_at(DateTime.add(@now, -30, :minute))
      help = Trips.nearest_help(trip, nil, @now)

      assert {:phone, at} = help.from
      assert DateTime.compare(at, DateTime.add(@now, -30, :minute)) == :eq
      assert ids(help) == Enum.map([near, far | unplaced], & &1.id)
      assert [{_, near_km}, {_, far_km}, {_, nil}, {_, nil}, {_, nil}] = help.contacts
      assert_in_delta near_km, 11.12, 0.01
      assert_in_delta far_km, 90.7, 0.1

      assert ids(Trips.nearest_help(trip, "hospital", @now)) == [near.id, far.id]
      assert Trips.nearest_help(trip, "garage", @now).contacts == []
    end

    test "with no position in the last 30 minutes, measures from today's stops", %{
      trip: trip,
      far: far,
      near: near
    } do
      phone_at(DateTime.add(@now, -31, :minute))
      help = Trips.nearest_help(trip, "hospital", @now)

      assert help.from == :stops
      assert [{%{id: far_id}, +0.0}, {%{id: near_id}, _}] = help.contacts
      assert {far_id, near_id} == {far.id, near.id}
    end

    test "with neither, lists every contact by city", %{trip: trip, unplaced: unplaced} do
      help = Trips.nearest_help(trip, nil, DateTime.add(@now, 1, :day))

      assert help.from == nil
      assert Enum.all?(help.contacts, &match?({_, nil}, &1))
      assert Enum.take(ids(help), 2) == Enum.map(Enum.take(unplaced, 2), & &1.id)
    end
  end

  describe "road or parked (AL-04)" do
    test "follows the days with legs of the trip in progress", %{scope: scope} do
      trip =
        trip_fixture(scope, %{departure_date: ~D[2026-03-10], time_zone: "America/Sao_Paulo"})

      {:ok, road_day} = Trips.add_day(scope, trip)
      {:ok, _rest_day} = Trips.add_day(scope, trip)
      {:ok, _} = Trips.add_leg(scope, road_day, %{name: "Trecho"})

      # Day 1 in the trip's time zone, before and after the trip starts.
      assert Trips.mode_at(~U[2026-03-10 15:00:00Z]) == :parked
      {:ok, trip} = Trips.start_trip(scope, trip)
      assert Trips.mode_at(~U[2026-03-10 15:00:00Z]) == :road
      # 23:00 local on day 1 is already the 11th in UTC.
      assert Trips.mode_at(~U[2026-03-11 02:00:00Z]) == :road
      # Day 2 has no legs: a rest day. Day 3 is not planned.
      assert Trips.mode_at(~U[2026-03-11 15:00:00Z]) == :parked
      assert Trips.mode_at(~U[2026-03-12 15:00:00Z]) == :parked

      {:ok, _} = Trips.finish_trip(scope, trip)
      assert Trips.mode_at(~U[2026-03-10 15:00:00Z]) == :parked
    end

    test "a driving day is parked outside its driving hours", %{scope: scope} do
      trip =
        trip_fixture(scope, %{departure_date: ~D[2026-03-10], time_zone: "America/Sao_Paulo"})

      {:ok, day1} = Trips.add_day(scope, trip, %{drive_start: "08:00", drive_end: "18:00"})
      {:ok, day2} = Trips.add_day(scope, trip, %{drive_end: "12:00"})
      {:ok, _rest_day} = Trips.add_day(scope, trip, %{drive_start: "08:00", drive_end: "18:00"})
      for day <- [day1, day2], do: {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.start_trip(scope, trip)

      # Day 1, local time (UTC-3): 07:59 parked, 08:00 road, 17:59 road, 18:00 parked.
      assert Trips.mode_at(~U[2026-03-10 10:59:00Z]) == :parked
      assert Trips.mode_at(~U[2026-03-10 11:00:00Z]) == :road
      assert Trips.mode_at(~U[2026-03-10 20:59:00Z]) == :road
      assert Trips.mode_at(~U[2026-03-10 21:00:00Z]) == :parked
      # Day 2 has only an end: on the road from midnight until noon.
      assert Trips.mode_at(~U[2026-03-11 03:00:00Z]) == :road
      assert Trips.mode_at(~U[2026-03-11 15:00:00Z]) == :parked
      # Day 3 has hours but no legs: a rest day stays parked.
      assert Trips.mode_at(~U[2026-03-12 15:00:00Z]) == :parked
    end

    test "each day reads the clock of its own zones", %{scope: scope} do
      trip =
        trip_fixture(scope, %{departure_date: ~D[2027-06-10], time_zone: "Pacific/Auckland"})

      # Day 1 starts in the trip's zone (UTC+12) and ends in Chatham (UTC+12:45).
      {:ok, day1} =
        Trips.add_day(scope, trip, %{
          end_time_zone: "Pacific/Chatham",
          drive_start: "08:00",
          drive_end: "17:30"
        })

      # Day 2 is all in Chatham.
      {:ok, day2} =
        Trips.add_day(scope, trip, %{
          time_zone: "Pacific/Chatham",
          drive_start: "08:00",
          drive_end: "17:30"
        })

      for day <- [day1, day2], do: {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.start_trip(scope, trip)

      # Day 1 starts at 08:00 in Auckland and ends at 17:30 in Chatham, which
      # is 16:45 in Auckland.
      assert Trips.mode_at(~U[2027-06-09 19:59:00Z]) == :parked
      assert Trips.mode_at(~U[2027-06-09 20:00:00Z]) == :road
      assert Trips.mode_at(~U[2027-06-10 04:44:00Z]) == :road
      assert Trips.mode_at(~U[2027-06-10 04:45:00Z]) == :parked
      # Day 2 starts at 08:00 in Chatham, 07:15 in Auckland.
      assert Trips.mode_at(~U[2027-06-10 19:14:00Z]) == :parked
      assert Trips.mode_at(~U[2027-06-10 19:15:00Z]) == :road
      assert Trips.mode_at(~U[2027-06-11 04:45:00Z]) == :parked
    end

    test "driving hours are wall-clock times, across a DST change", %{scope: scope} do
      # 2026-03-08 in New York: 02:00 EST jumps to 03:00 EDT, so 02:30 never happens.
      trip =
        trip_fixture(scope, %{departure_date: ~D[2026-03-08], time_zone: "America/New_York"})

      {:ok, day} = Trips.add_day(scope, trip, %{drive_start: "02:30", drive_end: "20:00"})
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})
      {:ok, _} = Trips.start_trip(scope, trip)

      # 01:59 EST, then 03:00 EDT, the first instant after the skipped start.
      assert Trips.mode_at(~U[2026-03-08 06:59:00Z]) == :parked
      assert Trips.mode_at(~U[2026-03-08 07:00:00Z]) == :road
      # 19:59 and 20:00 EDT.
      assert Trips.mode_at(~U[2026-03-08 23:59:00Z]) == :road
      assert Trips.mode_at(~U[2026-03-09 00:00:00Z]) == :parked
    end
  end

  describe "road figures (#112)" do
    # Stands for Overlander.Trips.RouteLeg having found the road.
    defp routed(scope, trip, leg, metres, seconds) do
      stops =
        Enum.find_value(days(scope, trip), &Enum.find(&1.legs, fn l -> l.id == leg.id end)).stops

      Repo.update_all(from(l in Leg, where: l.id == ^leg.id),
        set: [
          route: if(metres, do: [[-30.5, -20.25], [-31.0, -21.0]]),
          route_key: RoadRoute.key(stops),
          route_metres: metres,
          route_seconds: seconds
        ]
      )
    end

    defp leg_with_stops(scope, day, count) do
      {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho"})

      for i <- 1..count//1,
          do: {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.5, -2#{i}"}))

      leg
    end

    defp figures(scope, trip), do: scope |> Trips.get_trip(trip.id) |> Trips.road_figures()

    test "sums each day's legs and the trip, from roads found only", %{scope: scope} do
      trip = trip_fixture(scope)
      {:ok, one} = Trips.add_day(scope, trip, %{drive_start: "08:00", drive_end: "10:00"})
      {:ok, two} = Trips.add_day(scope, trip)
      {:ok, _rest} = Trips.add_day(scope, trip)

      a = leg_with_stops(scope, one, 2)
      b = leg_with_stops(scope, one, 3)
      # One stop is not a drive: it neither counts nor waits.
      _ = leg_with_stops(scope, one, 1)
      c = leg_with_stops(scope, two, 2)
      d = leg_with_stops(scope, two, 2)

      # Nothing known yet: no day has figures, four legs wait.
      assert %{days: days, metres: 0, seconds: 0, missing: 4, driving_days: 2} =
               figures(scope, trip)

      assert days == %{}

      routed(scope, trip, a, 100_000, 3_600)
      routed(scope, trip, b, 50_500, 7_200)
      routed(scope, trip, c, 20_000, 1_800)
      # OSRM found no road for d: its day waits, never a straight-line guess.
      routed(scope, trip, d, nil, nil)

      # Three hours of driving between 08:00 and 10:00: one hour short.
      one_id = one.id

      assert %{
               days: %{^one_id => %{metres: 150_500, seconds: 10_800, short: 3_600}} = days,
               metres: 170_500,
               seconds: 12_600,
               missing: 1,
               driving_days: 2
             } = figures(scope, trip)

      refute Map.has_key?(days, two.id)

      routed(scope, trip, d, 30_000, 1_200)

      assert %{days: %{^one_id => _} = days, missing: 0, seconds: 13_800} = figures(scope, trip)
      # All day long: it fits.
      assert days[two.id] == %{metres: 50_000, seconds: 3_000, short: nil}

      # Compared in whole minutes, as shown: 2 h 00 min fits 08:00-10:00,
      # 2 h 01 min does not.
      routed(scope, trip, b, 50_500, 3_629)
      assert %{days: %{^one_id => %{short: nil}}} = figures(scope, trip)
      routed(scope, trip, b, 50_500, 3_630)
      assert %{days: %{^one_id => %{short: 60}}} = figures(scope, trip)
    end

    test "driving hours last from their start to their end; blank is the day's edge" do
      utc = %Trip{time_zone: "Etc/UTC", departure_date: ~D[2027-06-10]}
      assert Day.driving_seconds(%Day{position: 1}, utc) == 86_400

      assert Day.driving_seconds(%Day{position: 1, drive_start: ~T[08:00:00]}, utc) ==
               16 * 3_600

      assert Day.driving_seconds(
               %Day{position: 1, drive_start: ~T[08:00:00], drive_end: ~T[17:30:00]},
               utc
             ) == 9 * 3_600 + 1_800

      # 08:00 in Auckland (UTC+12) to 17:30 in Chatham (UTC+12:45): 8 h 45 min.
      crossing = %Day{
        position: 1,
        time_zone: "Pacific/Auckland",
        end_time_zone: "Pacific/Chatham",
        drive_start: ~T[08:00:00],
        drive_end: ~T[17:30:00]
      }

      assert Day.driving_seconds(crossing, utc) == 8 * 3_600 + 45 * 60
      assert Day.driving_seconds(%{crossing | end_time_zone: "Nowhere"}, utc) == nil
    end
  end
end
