defmodule OverlanderWeb.TripLiveTest do
  use OverlanderWeb.ConnCase, async: true

  import Overlander.TripsFixtures
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Repo
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, Requirement, RoadRoute, Stop}

  setup :log_in_owner

  setup %{owner: owner} do
    %{scope: Scope.for_user(owner)}
  end

  defp day_titles(scope, trip), do: Enum.map(Trips.get_trip(scope, trip.id).days, & &1.title)

  test "readers cannot open the trip pages", %{conn: conn, owner: owner, scope: scope} do
    trip = trip_fixture(scope)
    {reader, _} = reader_fixture(owner)
    conn = log_in(recycle(conn), reader)

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/trips")
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/trips/#{trip.id}")
  end

  test "creates a trip and opens it", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/trips")

    view
    |> form("#new-trip-form",
      trip: %{name: "Viagem nova", departure_date: "2026-05-10", time_zone: "Etc/UTC"}
    )
    |> render_submit()

    {path, _flash} = assert_redirect(view)
    {:ok, show, _} = live(conn, path)
    assert has_element?(show, "#trip-header", "Viagem nova")
    assert has_element?(show, "#trip-header", "Saída: 10/05/2026 (Etc/UTC)")
  end

  test "shows errors for a bad time zone", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/trips")

    # The zone is chosen from a list (#232); one the list lacks is still refused.
    assert has_element?(
             view,
             ~s(#new-trip-form select[name="trip[time_zone]"] option[value="Etc/UTC"])
           )

    html =
      view
      |> form("#new-trip-form", trip: %{name: "X"})
      |> render_submit(%{trip: %{time_zone: "Mars/Olympus"}})

    assert html =~ "não é um fuso IANA conhecido"
  end

  test "a zone the list lacks (an older name) stays chosen when the trip is saved (#232)", %{
    conn: conn,
    scope: scope
  } do
    trip = trip_fixture(scope, %{time_zone: "UTC"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#edit-trip") |> render_click()

    assert has_element?(
             view,
             ~s(#trip-form select[name="trip[time_zone]"] option[value="UTC"][selected])
           )

    view |> form("#trip-form", trip: %{name: "Outro nome"}) |> render_submit()
    assert Trips.get_trip(scope, trip.id).time_zone == "UTC"
  end

  test "builds days, legs and stops; dates follow the departure", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#add-day") |> render_click()
    view |> element("#add-day") |> render_click()
    [day1, day2] = Trips.get_trip(scope, trip.id).days

    assert has_element?(view, "#day-#{day1.id}", "Dia 1 · dom 10/05")
    assert has_element?(view, "#day-#{day2.id}", "Dia 2 · seg 11/05")

    view |> element("#show-add-leg-#{day1.id}") |> render_click()
    view |> form("#add-leg-#{day1.id}", leg: %{name: "Primeiro trecho"}) |> render_submit()
    [leg] = Trips.get_trip(scope, trip.id).days |> hd() |> Map.fetch!(:legs)

    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    view
    |> form("#add-stop-#{leg.id}",
      stop: %{name: "Posto do km 10", kind: "fuel", coordinates: "-30.5, -20.25"}
    )
    |> render_submit()

    assert has_element?(view, "#leg-#{leg.id}", "Posto do km 10")
    assert has_element?(view, "#leg-#{leg.id} a[href*='mlat=-30.5']")

    view |> element("#edit-trip") |> render_click()
    view |> form("#trip-form", trip: %{departure_date: "2026-06-01"}) |> render_submit()
    assert has_element?(view, "#day-#{day2.id}", "Dia 2 · ter 02/06")
  end

  test "a leg with two stops or more opens in Google Maps, in parts when long", %{
    conn: conn,
    scope: scope
  } do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, short} = Trips.add_leg(scope, day, %{name: "Curto"})
    {:ok, long} = Trips.add_leg(scope, day, %{name: "Longo"})
    {:ok, _} = Trips.add_stop(scope, short, stop_attrs(%{coordinates: "-30.5, -20.25"}))

    for i <- 1..6,
        do: {:ok, _} = Trips.add_stop(scope, long, stop_attrs(%{coordinates: "-31, -2#{i}"}))

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    refute has_element?(view, "#directions-#{short.id}")
    assert has_element?(view, "#directions-#{long.id}", "abra em partes")

    assert has_element?(
             view,
             ~s|#directions-#{long.id} a[aria-label="Abrir no Google Maps: Longo, parte 1 de 2"][target=_blank][rel=noopener][href^="https://www.google.com/maps/dir/?api=1&origin=-31.0%2C-21.0&destination=-31.0%2C-25.0&waypoints="]|,
             "Parte 1 de 2"
           )

    assert has_element?(
             view,
             ~s|#directions-#{long.id} a[aria-label$="parte 2 de 2"][href*="origin=-31.0%2C-25.0&destination=-31.0%2C-26.0&travelmode"]|
           )

    {:ok, _} = Trips.add_stop(scope, short, stop_attrs(%{coordinates: "-30.75, -20.5"}))
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(
             view,
             ~s|#directions-#{short.id} a[aria-label="Abrir no Google Maps: Curto"][href*="destination=-30.75%2C-20.5"]|,
             "Abrir no Google Maps"
           )
  end

  test "each leg and driving day shows its road distance and time, the trip its totals; a short day is flagged",
       %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip, %{drive_start: "08:00", drive_end: "10:00"})
    {:ok, _rest} = Trips.add_day(scope, trip)
    {:ok, a} = Trips.add_leg(scope, day, %{name: "Trecho A"})
    {:ok, b} = Trips.add_leg(scope, day, %{name: "Trecho B"})
    {:ok, single} = Trips.add_leg(scope, day, %{name: "Uma parada"})

    for leg <- [a, b],
        coordinates <- ["-30.5, -20.25", "-31, -21"],
        do: {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: coordinates}))

    {:ok, _} = Trips.add_stop(scope, single, stop_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    # Before the job: no figure and no straight-line guess.
    assert has_element?(view, "#leg-road-#{a.id}", "Buscando a estrada")
    assert has_element?(view, "#leg-road-#{single.id}", "Adicione mais uma parada")
    refute has_element?(view, "#day-road-#{day.id}")

    assert has_element?(
             view,
             "#trip-totals",
             "2 dias · distância e tempo de direção quando mais 2 trechos tiverem estrada"
           )

    # The job stores A's road and OSRM's answer that B has none, then tells
    # the page (Overlander.Trips.RouteLeg).
    route(a, [[-30.5, -20.25], [-31.0, -21.0]], 123_456, 9_000)
    route(b, nil, nil, nil)
    send(view.pid, {:routed, b.id})

    assert has_element?(view, "#leg-road-#{a.id}", "123 km · 2 h 30 min pela estrada")
    assert has_element?(view, "#leg-road-#{b.id}", "Nenhuma estrada encontrada")
    refute has_element?(view, "#day-road-#{day.id}")
    assert has_element?(view, "#trip-totals", "quando mais 1 trecho tiver estrada")

    # B moved onto a road: the day sums both and lacks an hour of driving.
    # While a form other than a new stop's is open the page waits, so nothing
    # typed in it is lost; closing the form shows it.
    view |> element("#actions-leg-#{a.id} button", "Editar") |> render_click()
    route(b, [[-30.5, -20.25], [-31.0, -21.0]], 20_000, 1_800)
    send(view.pid, {:routed, b.id})
    assert has_element?(view, "#leg-road-#{b.id}", "Nenhuma estrada encontrada")
    view |> element("#edit-leg-#{a.id} button", "Cancelar") |> render_click()

    assert has_element?(view, "#day-road-#{day.id}", "Pela estrada: 143 km · 3 h 00 min")

    assert has_element?(
             view,
             "#day-short-#{day.id}[role=alert]",
             "A direção leva 3 h 00 min: 1 h 00 min a mais que o horário de direção do dia."
           )

    assert has_element?(
             view,
             "#trip-totals",
             "2 dias · 143 km · 3 h 00 min ao volante · 3 h 00 min por dia de estrada, em média"
           )

    # All day long, three hours fit.
    view |> element("#actions-day-#{day.id} button", "Editar") |> render_click()

    view
    |> form("#edit-day-#{day.id}", day: %{drive_start: "", drive_end: ""})
    |> render_submit()

    assert has_element?(view, "#day-road-#{day.id}")
    refute has_element?(view, "#day-short-#{day.id}")
  end

  # Stands for Overlander.Trips.RouteLeg storing what OSRM answered for the
  # stops the leg has.
  defp route(leg, line, metres, seconds) do
    stops = Repo.all(from s in Stop, where: s.leg_id == ^leg.id, order_by: s.position)

    Repo.update_all(from(l in Leg, where: l.id == ^leg.id),
      set: [
        route: line,
        route_key: RoadRoute.key(stops),
        route_metres: metres,
        route_seconds: seconds
      ]
    )
  end

  test "bad coordinates keep the form open with an error", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "x"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    html =
      view
      |> form("#add-stop-#{leg.id}", stop: %{name: "P", kind: "rest", coordinates: "longe"})
      |> render_submit()

    assert html =~ "use &quot;lat, lon&quot;, por exemplo"
    assert has_element?(view, "#add-stop-#{leg.id}")
  end

  test "reorders with the arrow buttons and with a drop", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    for t <- ~w(A B C), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
    [a, _b, c] = Trips.get_trip(scope, trip.id).days
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view
    |> element("#actions-day-#{a.id} button[aria-label='Mover para baixo']")
    |> render_click()

    assert day_titles(scope, trip) == ~w(B A C)

    assert has_element?(
             view,
             "#actions-day-#{c.id} button[aria-label='Mover para baixo'][disabled]"
           )

    render_hook(view, "move", %{"type" => "day", "id" => to_string(c.id), "position" => 1})
    assert day_titles(scope, trip) == ~w(C B A)
  end

  test "edits and removes items", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#actions-day-#{day.id} button", "Editar") |> render_click()
    view |> form("#edit-day-#{day.id}", day: %{title: "Serra"}) |> render_submit()
    assert has_element?(view, "#day-#{day.id}", "Serra")

    view
    |> element("#actions-day-#{day.id} button[data-confirm]", "Remover")
    |> render_click()

    refute has_element?(view, "#day-#{day.id}")
  end

  test "marks a border day and books a stay; an overlap is refused, then shown after a move", %{
    conn: conn,
    scope: scope
  } do
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    for t <- ~w(A B C), do: {:ok, _} = Trips.add_day(scope, trip, %{title: t})
    [a, b, c] = Trips.get_trip(scope, trip.id).days
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#actions-day-#{c.id} button", "Editar") |> render_click()
    view |> form("#edit-day-#{c.id}", day: %{is_border_day: "true"}) |> render_submit()
    assert has_element?(view, "#border-day-#{c.id}", "Dia de fronteira")
    refute has_element?(view, "#border-day-#{a.id}")
    # A fact of the plan, not a status (ADR 0014, #230): a neutral tag with a flag.
    assert has_element?(view, "#border-day-#{c.id} .hero-flag-mini")
    refute has_element?(view, "#border-day-#{c.id}.badge-warning")
    # Removing is neutral at rest; red is kept for what failed.
    assert has_element?(view, "#actions-day-#{c.id} button", "Remover")
    refute has_element?(view, ".btn.text-error")

    view |> element("#show-add-lodging-#{a.id}") |> render_click()
    assert has_element?(view, "#picker-add-lodging-#{a.id}-map")

    view
    |> form("#add-lodging-#{a.id}",
      lodging: %{
        name: "Pousada Teste",
        coordinates: "-30.5, -20.25",
        nights: "2",
        check_in: "14:00",
        phone: "+00 (00) 0000-0000",
        booking_url: "https://reservas.example.com/teste"
      }
    )
    |> render_submit()

    assert has_element?(
             view,
             "#day-#{a.id}",
             "2 noites, check-out Dia 3 · ter 12/05 · check-in a partir das 14:00"
           )

    assert has_element?(view, ~s(#day-#{a.id} a[href="tel:+000000000000"]))
    assert has_element?(view, ~s(#day-#{a.id} a[href="https://reservas.example.com/teste"]))
    refute has_element?(view, "#show-add-lodging-#{a.id}")

    view |> element("#show-add-lodging-#{b.id}") |> render_click()

    html =
      view
      |> form("#add-lodging-#{b.id}",
        lodging: %{name: "Hotel Teste", coordinates: "-31, -21", booking_url: "javascript:x"}
      )
      |> render_submit()

    assert html =~ "deve ser um link começando com https:// ou http://"
    assert html =~ "divide noites com a hospedagem que começa no dia 1"

    view |> element("#add-lodging-#{b.id} button", "Cancelar") |> render_click()
    view |> element("#show-add-lodging-#{c.id}") |> render_click()

    view
    |> form("#add-lodging-#{c.id}", lodging: %{name: "Hotel Teste", coordinates: "-31, -21"})
    |> render_submit()

    refute has_element?(view, "#lodging-overlap-#{c.id}")

    # Day C moves up to day 2, inside the two nights booked on day 1.
    view |> element("#actions-day-#{c.id} button[aria-label='Mover para cima']") |> render_click()

    assert has_element?(
             view,
             "#lodging-overlap-#{c.id}",
             "Divide uma noite com a hospedagem que começa no dia 1"
           )

    [%{lodging: lodging} | _] = Trips.get_trip(scope, trip.id).days
    view |> element("#actions-lodging-#{lodging.id} button", "Remover") |> render_click()
    refute has_element?(view, "#lodging-#{lodging.id}")
    refute has_element?(view, "#lodging-overlap-#{c.id}")
  end

  test "sets when a driving day's driving starts and ends", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, road} = Trips.add_day(scope, trip)
    {:ok, rest} = Trips.add_day(scope, trip)
    {:ok, _} = Trips.add_leg(scope, road, %{name: "Trecho"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, "#driving-#{road.id}", "Na estrada o dia todo")
    refute has_element?(view, "#driving-#{rest.id}")

    view |> element("#actions-day-#{road.id} button", "Editar") |> render_click()
    assert has_element?(view, "#edit-day-#{road.id} input[name='day[drive_start]']")

    view
    |> form("#edit-day-#{road.id}", day: %{drive_start: "09:00", drive_end: "08:00"})
    |> render_submit()

    assert has_element?(view, "#edit-day-#{road.id}", "deve ser depois do início")

    view
    |> form("#edit-day-#{road.id}", day: %{drive_start: "08:00", drive_end: "17:30"})
    |> render_submit()

    assert has_element?(view, "#driving-#{road.id}", "Na estrada 08:00–17:30")

    # A rest day has no driving, so its form does not offer hours.
    view |> element("#actions-day-#{rest.id} button", "Editar") |> render_click()
    assert has_element?(view, "#edit-day-#{rest.id}")
    refute has_element?(view, "#edit-day-#{rest.id} input[name='day[drive_start]']")
  end

  test "sets a day's time zones and shows which days are in another one", %{
    conn: conn,
    scope: scope
  } do
    trip =
      trip_fixture(scope, %{departure_date: ~D[2027-06-10], time_zone: "Pacific/Auckland"})

    {:ok, crossing} = Trips.add_day(scope, trip, %{drive_start: "08:00", drive_end: "17:30"})
    {:ok, away} = Trips.add_day(scope, trip)
    {:ok, home} = Trips.add_day(scope, trip)
    {:ok, _} = Trips.add_leg(scope, crossing, %{name: "Trecho"})

    {:ok, _} =
      Trips.add_lodging(scope, crossing, lodging_attrs(%{check_in: "15:00", check_out: "10:00"}))

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    refute has_element?(view, "#day-zone-#{crossing.id}")
    assert has_element?(view, "#driving-#{crossing.id}", "Na estrada 08:00–17:30")

    view |> element("#actions-day-#{crossing.id} button", "Editar") |> render_click()
    # Blank is the trip's zone, offered first and named (#232).
    assert has_element?(
             view,
             ~s(#edit-day-#{crossing.id} select[name="day[time_zone]"] option[value=""]),
             "Pacific/Auckland"
           )

    view
    |> form("#edit-day-#{crossing.id}")
    |> render_submit(%{day: %{end_time_zone: "Pacific/Nowhere"}})

    assert has_element?(view, "#edit-day-#{crossing.id}", "não é um fuso IANA conhecido")

    view
    |> form("#edit-day-#{crossing.id}", day: %{end_time_zone: "Pacific/Chatham"})
    |> render_submit()

    assert has_element?(
             view,
             "#day-zone-#{crossing.id}",
             "Cruza fusos horários: Pacific/Auckland → Pacific/Chatham"
           )

    assert has_element?(
             view,
             "#driving-#{crossing.id}",
             "Na estrada 08:00 (Pacific/Auckland)–17:30 (Pacific/Chatham)"
           )

    # Check-in where the day ends; check-out where day 2 starts, still the trip's zone.
    assert has_element?(
             view,
             "#day-#{crossing.id}",
             "check-in a partir das 15:00 (Pacific/Chatham)"
           )

    assert has_element?(view, "#day-#{crossing.id}", "check-out até 10:00 (Pacific/Auckland)")

    view |> element("#actions-day-#{away.id} button", "Editar") |> render_click()

    view
    |> form("#edit-day-#{away.id}", day: %{time_zone: "Pacific/Chatham"})
    |> render_submit()

    assert has_element?(view, "#day-zone-#{away.id}", "Fuso horário: Pacific/Chatham")
    # A fact, not an action: a neutral tag with a globe, not the brand blue.
    assert has_element?(view, "#day-zone-#{away.id} .hero-globe-alt-mini")
    refute has_element?(view, "#day-zone-#{away.id}.badge-info")
    refute has_element?(view, "#day-zone-#{home.id}")
    assert has_element?(view, "#day-#{crossing.id}", "check-out até 10:00 (Pacific/Chatham)")

    # The printout names the zones too, so its hours are not read in the wrong one.
    assert has_element?(
             view,
             "#itinerary-day-#{crossing.id} h2",
             "Cruza fusos horários: Pacific/Auckland → Pacific/Chatham"
           )

    assert has_element?(
             view,
             "#itinerary-day-#{crossing.id}",
             "Na estrada 08:00 (Pacific/Auckland)–17:30 (Pacific/Chatham)"
           )

    assert has_element?(view, "#itinerary-day-#{away.id} h2", "Fuso horário: Pacific/Chatham")
    refute has_element?(view, "#itinerary-day-#{home.id} h2", "Fuso")
  end

  test "a crossing day whose driving a departure set later turns around is flagged", %{
    conn: conn,
    scope: scope
  } do
    {attrs, departure} = dst_crossing_day()
    trip = trip_fixture(scope, %{time_zone: "Pacific/Tarawa"})
    {:ok, day} = Trips.add_day(scope, trip, attrs)
    {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})
    # Without legs a day is parked anyway and its form has no hours: no flag.
    {:ok, rest} = Trips.add_day(scope, trip, attrs)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    refute has_element?(view, "#driving-reversed-#{day.id}")

    view |> element("#edit-trip") |> render_click()
    view |> form("#trip-form", trip: %{departure_date: departure}) |> render_submit()

    assert has_element?(
             view,
             "#driving-reversed-#{day.id}[role=alert]",
             "a direção termina antes de começar"
           )

    refute has_element?(view, "#driving-reversed-#{rest.id}")

    # The open form takes its place, with the hours to change.
    view |> element("#actions-day-#{day.id} button", "Editar") |> render_click()
    refute has_element?(view, "#driving-reversed-#{day.id}")

    view
    |> form("#edit-day-#{day.id}", day: %{drive_end: "17:30"})
    |> render_submit()

    refute has_element?(view, "#driving-reversed-#{day.id}")
  end

  test "a driving day shows the sun at its first and last stop and warns of driving in the dark",
       %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, road} = Trips.add_day(scope, trip)
    {:ok, rest} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, road, %{name: "Trecho"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    refute has_element?(view, "#daylight-#{rest.id}")
    assert has_element?(view, "#daylight-#{road.id}", "ainda não têm paradas")

    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{name: "Ponto A", coordinates: "0.0, 0.0"}))
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#daylight-#{road.id}", "até a data de saída ser definida")

    # 2026-03-20 at 0°, 0°: dawn 05:43:31, sunrise 06:04:10, sunset 18:10:41, dusk 18:31:20 UTC.
    view |> element("#edit-trip") |> render_click()
    view |> form("#trip-form", trip: %{departure_date: "2026-03-20"}) |> render_submit()

    assert has_element?(
             view,
             "#daylight-#{road.id}",
             "Ponto A: amanhecer 05:44 · nascer do sol 06:04 · pôr do sol 18:11 · anoitecer 18:31"
           )

    assert has_element?(view, "#daylight-#{road.id}", "não tem horário de direção")
    assert has_element?(view, "#daylight-#{road.id}", "precisão de um ou dois minutos")

    view |> element("#actions-day-#{road.id} button", "Editar") |> render_click()

    view
    |> form("#edit-day-#{road.id}", day: %{drive_start: "05:00", drive_end: "19:00"})
    |> render_submit()

    assert has_element?(view, "#daylight-#{road.id}-dark", "Direção no escuro")

    assert has_element?(
             view,
             "#daylight-#{road.id}-dark",
             "44 minutos de direção antes do amanhecer · 29 minutos de direção depois de escurecer"
           )

    # The last stop is the one dusk is read at.
    {:ok, _} =
      Trips.add_stop(scope, leg, stop_attrs(%{name: "Ponto B", coordinates: "-30.5, -20.25"}))

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#daylight-#{road.id}", "Ponto B:")
    refute has_element?(view, "#daylight-#{road.id}-dark", "depois de escurecer")

    view |> element("#actions-day-#{road.id} button", "Editar") |> render_click()

    view
    |> form("#edit-day-#{road.id}", day: %{drive_start: "06:00", drive_end: "18:00"})
    |> render_submit()

    refute has_element?(view, "#daylight-#{road.id}-dark")
  end

  test "keeps the trip's contacts", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, "#contacts", "Nenhum contato ainda")
    view |> element("#show-add-contact") |> render_click()

    html =
      view
      |> form("#add-contact", contact: %{name: "Pessoa Teste", category: "vet", phone: "ligar"})
      |> render_submit()

    assert html =~ "use só dígitos, espaços e + ( ) - ."

    view
    |> form("#add-contact",
      contact: %{name: "Pessoa Teste", category: "vet", phone: "+00 0000", city: "Cidade Teste"}
    )
    |> render_submit()

    [contact] = Trips.get_trip(scope, trip.id).contacts
    assert has_element?(view, "#contact-#{contact.id}", "Veterinário")
    assert has_element?(view, "#contact-#{contact.id}", "Cidade Teste")
    assert has_element?(view, ~s(#contact-#{contact.id} a[href="tel:+000000"]))

    refute has_element?(
             view,
             "#actions-contact-#{contact.id} button[aria-label='Mover para cima']"
           )

    view |> element("#actions-contact-#{contact.id} button", "Editar") |> render_click()

    view
    |> form("#edit-contact-#{contact.id}", contact: %{category: "insurer"})
    |> render_submit()

    assert has_element?(view, "#contact-#{contact.id}", "Seguradora")

    view |> element("#actions-contact-#{contact.id} button", "Remover") |> render_click()
    refute has_element?(view, "#contact-#{contact.id}")
  end

  test "a contact gets a place like a stop and can be marked open 24 h", %{
    conn: conn,
    scope: scope
  } do
    trip = trip_fixture(scope)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#show-add-contact") |> render_click()
    assert has_element?(view, "#picker-add-contact [phx-hook=StopMap][data-form=add-contact]")

    view
    |> form("#add-contact",
      contact: %{
        name: "Hospital Teste",
        category: "hospital",
        coordinates: "-30.5, -20.25",
        open_24h: "true"
      }
    )
    |> render_submit()

    [contact] = Trips.get_trip(scope, trip.id).contacts
    assert %{lat: -30.5, lon: -20.25, open_24h: true} = contact
    assert has_element?(view, "#contact-#{contact.id}", "Hospital")
    assert has_element?(view, "#contact-24h-#{contact.id}", "Aberto 24 h")
    # Distances only on a trip in progress.
    refute has_element?(view, "#nearest-help")
    refute has_element?(view, "#contact-distance-#{contact.id}")

    view |> element("#actions-contact-#{contact.id} button", "Editar") |> render_click()
    assert has_element?(view, "#picker-edit-contact-#{contact.id}")
    assert has_element?(view, ~s(#edit-contact-#{contact.id} input[value="-30.5, -20.25"]))
  end

  test "on a trip in progress, contacts of a chosen type come nearest first", %{
    conn: conn,
    scope: scope
  } do
    now = DateTime.utc_now()
    trip = trip_fixture(scope, %{departure_date: DateTime.to_date(now)})
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho"})
    {:ok, _} = Trips.add_stop(scope, leg, stop_attrs(%{coordinates: "-30.5, -20.25"}))
    {:ok, _} = Trips.start_trip(scope, trip, now)

    add = fn attrs ->
      {:ok, contact} = Trips.add_contact(scope, trip, attrs)
      contact
    end

    far = add.(%{name: "Hospital Longe", category: "hospital", coordinates: "-30.5, -20.25"})

    near =
      add.(%{
        name: "Hospital Perto",
        category: "hospital",
        coordinates: "-31.1, -21",
        open_24h: true,
        phone: "+00 00 0000-0000"
      })

    vet = add.(%{name: "Veterinário Teste", category: "vet", city: "Cidade Teste"})

    # No phone position yet: from today's stop, on which the far one sits.
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#help-from", "parada de hoje mais próxima")
    assert has_element?(view, "#help-from", "30 min")
    assert has_element?(view, "#contact-distance-#{far.id}", "menos de 1 km")

    {:ok, :inserted, _} =
      Overlander.Telemetry.ingest(
        Overlander.EnvelopeFixtures.envelope(%{
          "source" => "iphone",
          "type" => "iphone.location",
          "ts" => Overlander.EnvelopeFixtures.ts_ago(5 * 60),
          "data" => %{"lat" => -31.0, "lon" => -21.0}
        })
      )

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    assert has_element?(view, "#help-from", "posição do celular de 5 min atrás")

    assert contact_ids(view) == [near.id, far.id, vet.id]
    assert has_element?(view, "#contact-distance-#{near.id}", "11 km")
    assert has_element?(view, "#contact-distance-#{far.id}", "91 km")
    refute has_element?(view, "#contact-distance-#{vet.id}")
    assert has_element?(view, "#contact-24h-#{near.id}")
    assert has_element?(view, ~s(#contact-#{near.id} a[href="tel:+000000000000"]))

    view |> form("#help-form", help: %{category: "hospital"}) |> render_change()
    assert contact_ids(view) == [near.id, far.id]

    view |> form("#help-form", help: %{category: "garage"}) |> render_change()
    assert contact_ids(view) == []
    assert has_element?(view, "#help-none")

    # Anything but a known type shows them all.
    render_change(view, "help_category", %{"help" => %{"category" => "x"}})
    assert contact_ids(view) == [near.id, far.id, vet.id]
  end

  defp contact_ids(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#contact-list > li")
    |> LazyHTML.attribute("id")
    |> Enum.map(&(&1 |> String.replace_prefix("contact-", "") |> String.to_integer()))
  end

  test "keeps documents and what a border day requires; shows what is missing or short", %{
    conn: conn,
    scope: scope
  } do
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    {:ok, a} = Trips.add_day(scope, trip)
    {:ok, b} = Trips.add_day(scope, trip, %{is_border_day: true})
    {:ok, _} = Trips.add_day(scope, trip)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    refute has_element?(view, "#requirements-#{a.id}")
    assert has_element?(view, "#requirements-#{b.id}", "nenhum ainda")
    view |> element("#show-add-requirement-#{b.id}") |> render_click()

    view
    |> form("#add-requirement-#{b.id}", requirement: %{document_kind: "Passaporte"})
    |> render_submit()

    assert has_element?(view, "#requirements-#{b.id}", "Passaporte")

    assert has_element?(
             view,
             "#requirement-gaps-#{b.id}",
             "Passaporte: nenhum documento deste tipo"
           )

    assert has_element?(view, ~s(#document-kinds option[value="Passaporte"]))

    # Day 2 is 2026-05-11: a passport valid until the 10th is refused.
    assert has_element?(view, "#documents", "Nenhum documento ainda")
    view |> element("#show-add-document") |> render_click()

    html =
      view
      |> form("#add-document",
        document: %{kind: "Passaporte", owner_name: "Pessoa Teste", valid_until: "2026-05-10"}
      )
      |> render_submit()

    assert html =~ "vence antes do dia 2, um dia de fronteira que o exige"

    view
    |> form("#add-document",
      document: %{
        kind: "Passaporte",
        owner_name: "Pessoa Teste",
        valid_until: "2026-05-11",
        physical_location: "Pasta azul"
      }
    )
    |> render_submit()

    [document] = Trips.get_trip(scope, trip.id).documents
    assert has_element?(view, "#document-#{document.id}", "Pessoa")
    assert has_element?(view, "#document-#{document.id}", "válido até 11/05/2026")
    assert has_element?(view, "#document-#{document.id}", "cópia em papel: Pasta azul")
    refute has_element?(view, "#requirement-gaps-#{b.id}")

    # Moving the border day to day 3 leaves the passport short; the day says so.
    view
    |> element("#actions-day-#{b.id} button[aria-label='Mover para baixo']")
    |> render_click()

    assert has_element?(
             view,
             "#requirement-gaps-#{b.id}",
             "Passaporte (Pessoa Teste) vence em 11/05/2026, antes deste dia"
           )

    # The mark stays while the day requires documents.
    view |> element("#actions-day-#{b.id} button", "Editar") |> render_click()

    html =
      view |> form("#edit-day-#{b.id}", day: %{is_border_day: "false"}) |> render_submit()

    assert html =~ "remova antes os documentos que este dia exige"
    view |> element("#edit-day-#{b.id} button", "Cancelar") |> render_click()

    requirement = Repo.get_by!(Requirement, day_id: b.id)
    view |> element("#requirement-#{requirement.id} button") |> render_click()
    refute has_element?(view, "#requirement-#{requirement.id}")

    view |> element("#actions-document-#{document.id} button", "Editar") |> render_click()

    view
    |> form("#edit-document-#{document.id}", document: %{owner: "car", owner_name: ""})
    |> render_submit()

    assert has_element?(view, "#document-#{document.id}", "Carro")
    view |> element("#actions-document-#{document.id} button", "Remover") |> render_click()
    refute has_element?(view, "#document-#{document.id}")
  end

  test "lists the travellers; a border day shows who lacks a required document", %{
    conn: conn,
    scope: scope
  } do
    trip = trip_fixture(scope, %{departure_date: ~D[2026-05-10]})
    {:ok, b} = Trips.add_day(scope, trip, %{is_border_day: true})
    {:ok, _} = Trips.add_requirement(scope, b, %{document_kind: "Passaporte"})
    {:ok, _} = Trips.add_document(scope, trip, document_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, "#travellers", "Ninguém na lista ainda")
    refute has_element?(view, "#requirement-gaps-#{b.id}")

    for name <- ["Pessoa Teste", "Pessoa Dois"] do
      view |> element("#show-add-traveller") |> render_click()
      view |> form("#add-traveller", traveller: %{type: "person", name: name}) |> render_submit()
    end

    [_, dois] = Trips.get_trip(scope, trip.id).travellers
    assert has_element?(view, "#traveller-#{dois.id}", "Pessoa Dois")
    assert has_element?(view, "#requirement-gaps-#{b.id}", "Passaporte: falta para Pessoa Dois")

    view |> element("#show-add-traveller") |> render_click()

    html =
      view
      |> form("#add-traveller", traveller: %{type: "person", name: "Pessoa Dois"})
      |> render_submit()

    assert html =~ "já está na lista"
    view |> element("#add-traveller button", "Cancelar") |> render_click()

    # Edit and move are not offered; crafted events do nothing.
    render_hook(view, "edit", %{"type" => "traveller", "id" => to_string(dois.id)})
    refute has_element?(view, "form[id^=edit-]")

    # Removing asks first, like every other removal on the page.
    view
    |> element(
      "#traveller-#{dois.id} button[aria-label='Remover Pessoa Dois'][data-confirm='Remover Pessoa Dois?']"
    )
    |> render_click()

    refute has_element?(view, "#traveller-#{dois.id}")
    refute has_element?(view, "#requirement-gaps-#{b.id}")
  end

  test "documents and requirements of another trip are left alone", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    other = trip_fixture(scope, %{name: "Outra"})
    {:ok, border} = Trips.add_day(scope, other, %{is_border_day: true})
    {:ok, requirement} = Trips.add_requirement(scope, border, %{document_kind: "Passaporte"})
    {:ok, document} = Trips.add_document(scope, other, document_attrs())
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    render_hook(view, "delete", %{"type" => "requirement", "id" => to_string(requirement.id)})
    render_hook(view, "delete", %{"type" => "document", "id" => to_string(document.id)})
    # A requirement has no edit form; a crafted event does nothing.
    render_hook(view, "edit", %{"type" => "requirement", "id" => to_string(requirement.id)})

    render_hook(view, "move", %{
      "type" => "document",
      "id" => to_string(document.id),
      "position" => 2
    })

    assert %{days: [%{requirements: [_]}], documents: [_]} = Trips.get_trip(scope, other.id)
  end

  test "ignores ids from another trip", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    other = trip_fixture(scope, %{name: "Outra"})
    {:ok, foreign} = Trips.add_day(scope, other, %{title: "não mexer"})
    {:ok, lodging} = Trips.add_lodging(scope, foreign, lodging_attrs())
    {:ok, contact} = Trips.add_contact(scope, other, %{name: "Pessoa Teste", category: "vet"})
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    render_hook(view, "delete", %{"type" => "day", "id" => to_string(foreign.id)})
    render_hook(view, "move", %{"type" => "day", "id" => to_string(foreign.id), "position" => 5})
    render_hook(view, "delete", %{"type" => "lodging", "id" => to_string(lodging.id)})
    render_hook(view, "delete", %{"type" => "contact", "id" => to_string(contact.id)})

    render_hook(view, "move", %{
      "type" => "contact",
      "id" => to_string(contact.id),
      "position" => 2
    })

    assert day_titles(scope, other) == ["não mexer"]
    assert %{days: [%{lodging: %{}}], contacts: [_]} = Trips.get_trip(scope, other.id)
  end

  test "a late submit with no open form does nothing", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    render_hook(view, "create", %{"leg" => %{"name" => "x"}})
    render_hook(view, "save", %{"day" => %{"title" => "x"}})
    assert render(view) =~ trip.name
  end

  test "start and finish buttons follow the state", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    refute has_element?(view, "#finish-trip")
    view |> element("#start-trip") |> render_click()
    assert has_element?(view, ~s(#trip-state[data-state="in_progress"]))

    view |> element("#finish-trip") |> render_click()
    assert has_element?(view, ~s(#trip-state[data-state="finished"]))
    refute has_element?(view, "#start-trip")
    refute has_element?(view, "#finish-trip")
  end

  test "an unknown or malformed trip id goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/trips"}}} = live(conn, ~p"/trips/999999")
    assert {:error, {:live_redirect, %{to: "/trips"}}} = live(conn, "/trips/12a")
  end

  test "nothing is draggable while a form is open", %{conn: conn, scope: scope} do
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, ~s(#day-#{day.id}[draggable="true"]))
    view |> element("#show-add-leg-#{day.id}") |> render_click()
    assert has_element?(view, ~s(#day-#{day.id}[draggable="false"]))
  end

  describe "printed itinerary (#118)" do
    setup %{scope: scope} do
      {:ok, trip} =
        Trips.import_trip(scope, %{
          "schema_version" => "0.3.0",
          "trip" => %{
            "name" => "Viagem impressa",
            "departure_date" => "2026-05-10",
            "departure_time" => "07:30",
            "time_zone" => "Etc/UTC",
            "state" => "planned",
            "days" => [
              %{
                "index" => 1,
                "notes" => "Sair cedo.",
                "drive_start" => "08:00",
                "drive_end" => "17:30",
                "legs" => [
                  %{
                    "name" => "Trecho 1",
                    "stops" => [
                      %{"name" => "Ponto A", "kind" => "start", "location" => ocean()},
                      %{"name" => "Ponto B", "kind" => "fuel", "location" => ocean()}
                    ]
                  }
                ],
                "lodging" => %{
                  "name" => "Pousada Teste",
                  "location" => ocean(),
                  "nights" => 2,
                  "check_in" => "14:00",
                  "address" => "Rua Inventada, 1",
                  "phone" => "+00 (00) 0000-0000",
                  "pet_policy" => "Cão pequeno aceito",
                  "parking" => "Pátio fechado"
                }
              },
              %{"index" => 2, "legs" => []},
              %{"index" => 3, "title" => "Fronteira", "is_border_day" => true, "legs" => []}
            ],
            "contacts" => [
              %{"name" => "Pessoa Teste", "category" => "vet", "phone" => "+00 1111 1111"},
              %{"name" => "Seguradora Teste", "category" => "insurer", "phone" => "+00 0000 0000"}
            ],
            "documents" => [
              %{
                "owner" => "person",
                "owner_name" => "Pessoa Teste",
                "kind" => "Passaporte",
                "valid_until" => "2030-01-31",
                "physical_location" => "Pasta azul"
              }
            ]
          }
        })

      %{trip: trip}
    end

    defp ocean, do: %{"lat" => -30.5, "lon" => -20.25}

    test "has each day, its stay, contacts by kind and documents", %{conn: conn, trip: trip} do
      [first, second, border] = trip.days
      {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

      assert has_element?(view, "#itinerary h1", "Viagem impressa")
      assert has_element?(view, "#itinerary", "Saída: 10/05/2026 07:30 (Etc/UTC)")
      assert has_element?(view, "#itinerary-as-of", "Roteiro como estava em")
      assert has_element?(view, "#itinerary-as-of", "(Etc/UTC)")

      day = "#itinerary-day-#{first.id}"
      assert has_element?(view, day, "Dia 1 · dom 10/05")
      assert has_element?(view, day, "Na estrada 08:00–17:30")
      assert has_element?(view, "#{day} ol > li", "Trecho 1")
      assert has_element?(view, "#{day} li li:first-child", "Partida: Ponto A")
      assert has_element?(view, "#{day} li li:last-child", "Posto: Ponto B")
      assert has_element?(view, day, "Pousada Teste")
      assert has_element?(view, day, "2 noites, check-out Dia 3 · ter 12/05")
      assert has_element?(view, day, "check-in a partir das 14:00")
      assert has_element?(view, day, "Rua Inventada, 1")
      assert has_element?(view, day, "+00 (00) 0000-0000")
      assert has_element?(view, day, "Pets: Cão pequeno aceito")
      assert has_element?(view, day, "Estacionamento: Pátio fechado")
      assert has_element?(view, day, "Sair cedo.")
      refute has_element?(view, day, "Dia de fronteira")

      refute has_element?(view, "#itinerary-day-#{second.id}", "Dia de fronteira")
      assert has_element?(view, "#itinerary-day-#{border.id} h2", "Fronteira")
      assert has_element?(view, "#itinerary-day-#{border.id} h2", "Dia de fronteira")

      # The insurer comes first, as in the contact form's kinds.
      assert has_element?(
               view,
               "#itinerary-contacts > div:nth-of-type(1)",
               "Seguradora Teste · +00 0000 0000"
             )

      assert has_element?(view, "#itinerary-contacts-insurer h3", "Seguradora")
      assert has_element?(view, "#itinerary-contacts-vet", "Pessoa Teste · +00 1111 1111")

      assert has_element?(
               view,
               "#itinerary-documents",
               "Passaporte · Pessoa Teste · válido até 31/01/2030 · cópia em papel: Pasta azul"
             )
    end

    test "is in the person's language", %{conn: conn, trip: trip} do
      conn = put_req_header(conn, "accept-language", "es")
      {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

      assert has_element?(view, "#itinerary-as-of", "Itinerario tal como estaba el")
      assert has_element?(view, "#itinerary-day-#{List.last(trip.days).id}", "Día de frontera")
    end
  end

  describe "export and import (AD-07)" do
    defp upload_trip(view, content) do
      view
      |> file_input("#import-trip-form", :trip_file, [
        %{name: "viagem.json", content: content, type: "application/json"}
      ])
      |> render_upload("viagem.json")

      view |> form("#import-trip-form") |> render_submit()
    end

    test "downloads the trip and imports it back as a new trip", %{conn: conn, scope: scope} do
      trip = trip_fixture(scope, %{name: "Viagem exportada"})
      {:ok, day} = Trips.add_day(scope, trip, %{title: "A"})
      {:ok, _} = Trips.add_leg(scope, day, %{name: "Trecho"})

      {:ok, show, _} = live(conn, ~p"/trips/#{trip.id}")
      assert has_element?(show, ~s(#export-trip[href="/trips/#{trip.id}/export"]))

      download = get(conn, ~p"/trips/#{trip.id}/export")
      assert response_content_type(download, :json)

      assert [disposition] = get_resp_header(download, "content-disposition")
      assert disposition =~ ~r/^attachment; .*filename\*=utf-8''Viagem%20exportada\.json$/

      {:ok, view, _} = live(conn, ~p"/trips")
      upload_trip(view, download.resp_body)

      {path, flash} = assert_redirect(view)
      assert flash["info"] == "Viagem importada."

      assert ["Viagem exportada", "Viagem exportada"] =
               Enum.map(Trips.list_trips(scope), & &1.name)

      {:ok, imported, _} = live(conn, path)
      assert has_element?(imported, "#days h2", "A")
    end

    test "a wrong file is refused with its problems and nothing changes", %{
      conn: conn,
      scope: scope
    } do
      {:ok, view, _} = live(conn, ~p"/trips")

      upload_trip(
        view,
        ~s({"schema_version": "0.3.0", "trip": {"name": "X", "state": "planned", "days": []}})
      )

      assert has_element?(view, "#import-problems", "#/trip: property 'time_zone' is required")

      upload_trip(view, "not json")
      assert has_element?(view, "#import-problems", "O arquivo não é um JSON válido.")
      assert Trips.list_trips(scope) == []
    end

    test "pasted export text imports like the file", %{conn: conn, scope: scope} do
      trip = trip_fixture(scope, %{name: "Viagem colada"})
      {:ok, _} = Trips.add_day(scope, trip, %{title: "A"})
      json = scope |> Trips.get_trip(trip.id) |> Trips.export_trip() |> JSON.encode!()

      {:ok, view, _} = live(conn, ~p"/trips")
      view |> form("#import-trip-form", import: %{text: json}) |> render_submit()

      {path, flash} = assert_redirect(view)
      assert flash["info"] == "Viagem importada."
      {:ok, imported, _} = live(conn, path)
      assert has_element?(imported, "#days h2", "A")
    end

    test "pasted text that can't be imported changes nothing", %{conn: conn, scope: scope} do
      {:ok, view, _} = live(conn, ~p"/trips")

      for {text, message} <- [
            {"not json", "O texto colado não é um JSON válido."},
            {String.duplicate(" ", 2_000_001) <> "{}", "O texto colado passa de 2 MB."},
            {"  ", "Escolha um arquivo ou cole o texto dele."},
            {~s({"schema_version": "0.3.0", "trip": {"name": "X", "state": "planned", "days": []}}),
             "#/trip: property 'time_zone' is required"}
          ] do
        view |> form("#import-trip-form", import: %{text: text}) |> render_submit()
        assert has_element?(view, "#import-problems", message), "no #{inspect(message)}"
      end

      # A forged event whose text is not a string counts as nothing pasted, without a crash.
      render_hook(view, "import", %{"import" => "not a map"})
      assert has_element?(view, "#import-problems", "Escolha um arquivo ou cole o texto dele.")

      assert Trips.list_trips(scope) == []
    end

    test "a file and pasted text together are refused", %{conn: conn, scope: scope} do
      {:ok, view, _} = live(conn, ~p"/trips")

      view
      |> file_input("#import-trip-form", :trip_file, [
        %{name: "viagem.json", content: "{}", type: "application/json"}
      ])
      |> render_upload("viagem.json")

      view |> form("#import-trip-form", import: %{text: "{}"}) |> render_submit()

      assert has_element?(
               view,
               "#import-problems",
               "Escolha um arquivo ou cole o texto dele, não os dois."
             )

      assert Trips.list_trips(scope) == []

      # Dropping the file leaves the pasted text to import.
      view |> element("#import-file-remove") |> render_click()
      refute has_element?(view, "#import-file-remove")
      refute has_element?(view, "#import-problems")
      trip = trip_fixture(scope)
      json = scope |> Trips.get_trip(trip.id) |> Trips.export_trip() |> JSON.encode!()
      view |> form("#import-trip-form", import: %{text: json}) |> render_submit()
      assert {_path, %{"info" => "Viagem importada."}} = assert_redirect(view)
    end

    test "export is for the owner only", %{conn: conn, owner: owner, scope: scope} do
      trip = trip_fixture(scope)
      assert get(conn, "/trips/999999/export").status == 404

      {reader, _} = reader_fixture(owner)
      assert get(log_in(recycle(conn), reader), ~p"/trips/#{trip.id}/export").status == 403
      assert get(build_conn(), ~p"/trips/#{trip.id}/export").status == 403
    end
  end
end
