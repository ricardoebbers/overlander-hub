defmodule OverlanderWeb.TripLive.StayCandidatesTest do
  # Candidate stays on the trip page (#120). Made-up places in open ocean only.
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Repo
  alias Overlander.Trips
  alias Overlander.Trips.StayCandidate

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope, %{departure_date: ~D[2030-05-10]})
    for _ <- 1..3, do: {:ok, _} = Trips.add_day(scope, trip)
    %{scope: scope, trip: trip, days: Trips.get_trip(scope, trip.id).days}
  end

  defp candidate_attrs(attrs \\ %{}),
    do: Map.merge(%{name: "Pousada Teste", coordinates: "-30.5, -20.25"}, attrs)

  defp candidates(scope, trip, position) do
    Trips.get_trip(scope, trip.id).days |> Enum.at(position - 1) |> Map.fetch!(:stay_candidates)
  end

  test "adds a candidate with a supermarket; its link opens with the stay's dates", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [_, b, _]
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#show-add-candidate-#{b.id}") |> render_click()
    assert has_element?(view, "#picker-add-candidate-#{b.id}-map")
    refute has_element?(view, "#show-add-candidate-#{b.id}")

    # "+ Supermarket" adds a row (the button sends the form's change event).
    view
    |> element("#add-candidate-#{b.id}")
    |> render_change(%{"stay_candidate" => %{"name" => "", "supermarkets_sort" => ["new"]}})

    assert has_element?(
             view,
             ~s(#add-candidate-#{b.id} input[name="stay_candidate[supermarkets][0][name]"])
           )

    view
    |> form("#add-candidate-#{b.id}",
      stay_candidate: %{
        name: "Pousada Teste",
        coordinates: "-30.5, -20.25",
        nights: "2",
        booking_url: "https://www.booking.com/hotel/xx/pousada-teste.html",
        rating: "8.7",
        reviews: "120",
        price_per_night: "250",
        currency: "BRL",
        centre_km: "1.2",
        air_conditioning: "true",
        pet_policy: "até 10 kg",
        checked_on: "2030-03-01",
        supermarkets: %{
          "0" => %{name: "Mercado Teste", coordinates: "-30.501, -20.249", walk_m: "350"}
        }
      }
    )
    |> render_submit()

    [candidate] = candidates(scope, trip, 2)
    refute has_element?(view, "#add-candidate-#{b.id}")

    assert has_element?(
             view,
             "#candidate-figures-#{candidate.id}",
             "2 noites · nota 8.7 (120 avaliações) · 250 BRL por noite · 1.2 km do centro · ar-condicionado"
           )

    assert has_element?(
             view,
             ~s(#candidate-link-#{candidate.id}[href="https://www.booking.com/hotel/xx/pousada-teste.html?checkin=2030-05-11&checkout=2030-05-13"]),
             "Abrir o link com 11/05/2030 a 13/05/2030"
           )

    assert has_element?(
             view,
             ~s(#candidate-supermarkets-#{candidate.id} a[href*="travelmode=walking"]),
             "Como chegar a pé"
           )

    assert has_element?(view, "#candidate-#{candidate.id}", "350 m a pé")
    assert has_element?(view, "#candidate-#{candidate.id}", "Valores conferidos em 01/03/2030")
    assert has_element?(view, "#candidates-stay-#{b.id}", "Nenhuma hospedagem escolhida")
  end

  test "shows a refused link and edits a candidate", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [a | _]
  } do
    {:ok, candidate} =
      Trips.add_stay_candidate(scope, a, candidate_attrs(%{booking_url: "https://example.com/p"}))

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    # Another site: the plain link.
    assert has_element?(
             view,
             ~s(#candidate-link-#{candidate.id}[href="https://example.com/p"]),
             "Abrir o link"
           )

    view |> element("#candidate-actions-#{candidate.id} button", "Editar") |> render_click()

    html =
      view
      |> form("#edit-candidate-#{candidate.id}", stay_candidate: %{booking_url: "javascript:x"})
      |> render_submit()

    assert html =~ "deve ser um link começando com https:// ou http://"

    view
    |> form("#edit-candidate-#{candidate.id}",
      stay_candidate: %{name: "Pousada Teste Nova", booking_url: ""}
    )
    |> render_submit()

    refute has_element?(view, "#edit-candidate-#{candidate.id}")
    assert has_element?(view, "#candidate-#{candidate.id}", "Pousada Teste Nova")
    refute has_element?(view, "#candidate-link-#{candidate.id}")
  end

  test "favourites, and only the favourites grouped by day", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [a, b, c]
  } do
    {:ok, plain} = Trips.add_stay_candidate(scope, a, candidate_attrs(%{name: "Hotel Teste"}))
    {:ok, liked} = Trips.add_stay_candidate(scope, a, candidate_attrs())
    {:ok, other} = Trips.add_stay_candidate(scope, c, candidate_attrs(%{name: "Camping Teste"}))
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#candidate-favourite-#{liked.id}") |> render_click()
    view |> element("#candidate-favourite-#{other.id}") |> render_click()
    assert has_element?(view, ~s(#candidate-favourite-#{liked.id}[aria-pressed="true"]))
    assert [%StayCandidate{id: first}, _] = candidates(scope, trip, 1)
    assert first == liked.id

    view |> element("#candidates-favourites-only") |> render_click()
    assert has_element?(view, ~s(#candidates-favourites-only[aria-pressed="true"]))
    assert has_element?(view, "#candidates-day-#{a.id} #candidate-#{liked.id}")
    refute has_element?(view, "#candidate-#{plain.id}")
    refute has_element?(view, "#candidates-day-#{b.id}")
    assert has_element?(view, "#candidates-day-#{c.id} #candidate-#{other.id}")

    # Unmarking the last favourites leaves a hint.
    view |> element("#candidate-favourite-#{liked.id}") |> render_click()
    view |> element("#candidate-favourite-#{other.id}") |> render_click()
    assert has_element?(view, "#candidates-no-favourites")
    refute Repo.get!(StayCandidate, liked.id).favourite
  end

  test "picking makes it the day's stay; another one can be picked later", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [a | _]
  } do
    {:ok, first} = Trips.add_stay_candidate(scope, a, candidate_attrs(%{nights: "2"}))

    {:ok, second} =
      Trips.add_stay_candidate(
        scope,
        a,
        candidate_attrs(%{name: "Hotel Teste", coordinates: "-31, -21"})
      )

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    # Nothing to replace yet: no question asked.
    refute has_element?(view, "#candidate-pick-#{first.id}[data-confirm]")
    view |> element("#candidate-pick-#{first.id}") |> render_click()

    assert has_element?(view, "#day-#{a.id}", "2 noites, check-out Dia 3")
    assert has_element?(view, "#candidates-stay-#{a.id}", "Hospedagem: Pousada Teste")
    assert has_element?(view, "#candidate-chosen-#{first.id}", "Hospedagem escolhida")
    # The chosen one copies its edits to the stay, without asking.
    assert has_element?(view, "#candidate-pick-#{first.id}", "Atualizar a hospedagem")
    refute has_element?(view, "#candidate-pick-#{first.id}[data-confirm]")

    assert has_element?(
             view,
             ~s(#candidate-pick-#{second.id}[data-confirm="Substituir a hospedagem Pousada Teste por Hotel Teste? Os horários de check-in e check-out são apagados."])
           )

    view |> element("#candidate-pick-#{second.id}") |> render_click()
    assert has_element?(view, "#candidates-stay-#{a.id}", "Hospedagem: Hotel Teste")
    assert has_element?(view, "#candidate-chosen-#{second.id}")
    assert has_element?(view, "#candidate-pick-#{first.id}")
    assert length(candidates(scope, trip, 1)) == 2

    # Removing the chosen candidate keeps the stay.
    view |> element("#candidate-actions-#{second.id} button", "Remover") |> render_click()
    refute has_element?(view, "#candidate-#{second.id}")
    assert has_element?(view, "#candidates-stay-#{a.id}", "Hospedagem: Hotel Teste")
  end

  test "a stay form left open is closed by a pick, so it cannot write over it", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [a | _]
  } do
    {:ok, stay} = Trips.add_lodging(scope, a, lodging_attrs(%{name: "Hotel Teste"}))
    {:ok, candidate} = Trips.add_stay_candidate(scope, a, candidate_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#actions-lodging-#{stay.id} button", "Editar") |> render_click()
    assert has_element?(view, "#edit-lodging-#{stay.id}")
    view |> element("#candidate-pick-#{candidate.id}") |> render_click()
    refute has_element?(view, "#edit-lodging-#{stay.id}")
    assert has_element?(view, "#lodging-#{stay.id}", "Pousada Teste")
  end

  test "up to 5 supermarkets: the add button goes at the fifth", %{
    conn: conn,
    trip: trip,
    days: [a | _]
  } do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-add-candidate-#{a.id}") |> render_click()
    market = %{"name" => "Mercado Teste", "coordinates" => "-30.5, -20.25"}

    for n <- 1..5 do
      markets = for i <- 0..(n - 2)//1, into: %{}, do: {"#{i}", market}

      view
      |> element("#add-candidate-#{a.id}")
      |> render_change(%{
        "stay_candidate" => %{
          "name" => "Pousada Teste",
          "supermarkets" => markets,
          "supermarkets_sort" => Enum.map(0..(n - 2)//1, &to_string/1) ++ ["new"]
        }
      })
    end

    assert has_element?(view, ~s(input[name="stay_candidate[supermarkets][4][name]"]))
    refute has_element?(view, "#add-candidate-#{a.id}-add-supermarket")
  end

  test "a pick that would share a night with another stay is refused on the candidate", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [a, b, _]
  } do
    {:ok, _} = Trips.add_lodging(scope, a, lodging_attrs(%{name: "Hotel Teste", nights: 2}))
    {:ok, candidate} = Trips.add_stay_candidate(scope, b, candidate_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#candidate-pick-#{candidate.id}") |> render_click()

    assert has_element?(
             view,
             "#candidate-refused-#{candidate.id}",
             "Não escolhida: divide noites com a hospedagem que começa no dia 1"
           )

    assert has_element?(view, "#candidates-stay-#{b.id}", "Nenhuma hospedagem escolhida")
  end

  test "ignores a day or candidate of another trip", %{
    conn: conn,
    scope: scope,
    trip: trip,
    days: [a | _]
  } do
    {:ok, mine} = Trips.add_stay_candidate(scope, a, candidate_attrs())
    other = trip_fixture(scope, %{name: "Outra"})
    {:ok, foreign_day} = Trips.add_day(scope, other)
    {:ok, foreign} = Trips.add_stay_candidate(scope, foreign_day, candidate_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    forged = %{"id" => to_string(foreign.id)}

    view
    |> element("#candidate-favourite-#{mine.id}")
    |> render_click(Map.put(forged, "on", "true"))

    view |> element("#candidate-pick-#{mine.id}") |> render_click(forged)
    view |> element("#candidate-actions-#{mine.id} button", "Editar") |> render_click(forged)
    refute has_element?(view, "#edit-candidate-#{foreign.id}")
    view |> element("#candidate-actions-#{mine.id} button", "Remover") |> render_click(forged)

    view
    |> element("#show-add-candidate-#{a.id}")
    |> render_click(%{"day" => to_string(foreign_day.id)})

    refute has_element?(view, "#add-candidate-#{foreign_day.id}")

    assert %StayCandidate{favourite: false} = Repo.get(StayCandidate, foreign.id)
    # The forged id went instead of the button's own, so its candidate is untouched too.
    assert %StayCandidate{favourite: false} = Repo.get(StayCandidate, mine.id)
    assert %{days: [%{lodging: nil, stay_candidates: [_]}]} = Trips.get_trip(scope, other.id)
    assert %{lodging: nil} = hd(Trips.get_trip(scope, trip.id).days)
  end
end
