defmodule OverlanderWeb.TripLive.AddStopsTest do
  # Building a trip by hand (#205): stops go on a day in one step, the form
  # stays open for the next one, and each leg says what became of its road.
  use OverlanderWeb.ConnCase, async: true
  use Oban.Testing, repo: Overlander.Repo

  import Overlander.TripsFixtures
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.FakeNominatim
  alias Overlander.Repo
  alias Overlander.Trips
  alias Overlander.Trips.{Leg, RoadRoute, RouteLeg, Stop}

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip, %{title: "Litoral"})
    %{scope: scope, trip: trip, day: day}
  end

  defp legs(scope, trip), do: hd(Trips.get_trip(scope, trip.id).days).legs

  defp field(view, form, name) do
    view
    |> element("##{form} [name='stop[#{name}]']")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("value")
    |> List.first()
  end

  test "a day without legs takes stops one after another, the form staying open",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    view |> element("#show-add-day-stop-#{day.id}") |> render_click()
    form = "add-stop-day-#{day.id}"

    assert has_element?(
             view,
             ~s(#picker-add-day-#{day.id}-map[data-form="#{form}"]) <>
               ~s([data-field="stop[coordinates]"][data-name-field="stop[name]"])
           )

    view
    |> form("##{form}", stop: %{name: "Ilha Teste", coordinates: "-30.5, -20.25"})
    |> render_submit()

    # A leg named after the day came with it; the form is open and empty.
    assert [%Leg{id: leg_id, name: "Litoral", stops: [%Stop{name: "Ilha Teste"}]}] =
             legs(scope, trip)

    assert has_element?(view, "#stops-#{leg_id}", "Ilha Teste")
    assert has_element?(view, "##{form}-added[role=status]", "Ilha Teste adicionada")
    assert field(view, form, "name") in [nil, ""]
    assert field(view, form, "coordinates") in [nil, ""]
    refute has_element?(view, "#show-add-day-stop-#{day.id}")
    assert has_element?(view, "#leg-road-#{leg_id}", "Adicione mais uma parada")

    view
    |> form("##{form}", stop: %{name: "Boia Teste", coordinates: "-31, -21"})
    |> render_submit()

    assert [%Leg{stops: [_, %Stop{name: "Boia Teste", position: 2}]}] = legs(scope, trip)
    assert has_element?(view, "##{form}-added", "Boia Teste adicionada")
    assert_enqueued(worker: RouteLeg, args: %{leg_id: leg_id})
    assert has_element?(view, "#leg-road-#{leg_id}[role=status]", "Buscando a estrada")

    # A bad stop keeps what was typed and says why.
    view |> form("##{form}", stop: %{name: "Longe", coordinates: "longe"}) |> render_submit()
    refute has_element?(view, "##{form}-added")
    assert has_element?(view, "##{form}", "use \"lat, lon\"")

    # The error follows the field until it is fixed.
    view
    |> form("##{form}", stop: %{name: "Longe", coordinates: "longe ainda"})
    |> render_change()

    assert has_element?(view, "##{form}", "use \"lat, lon\"")

    view
    |> form("##{form}", stop: %{name: "Longe", coordinates: "-31.5, -21.5"})
    |> render_change()

    refute has_element?(view, "##{form}", "use \"lat, lon\"")

    view |> element("##{form} button", "Fechar") |> render_click()
    refute has_element?(view, "##{form}")
  end

  test "each leg shows its road being looked up, found, or not found with a way to ask again",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    {:ok, a} = Trips.add_day_stop(scope, day, stop_attrs(%{coordinates: "-30.5, -20.25"}))
    {:ok, _} = Trips.add_day_stop(scope, day, stop_attrs(%{coordinates: "-31, -21"}))
    [leg] = legs(scope, trip)
    key = RoadRoute.key(leg.stops)
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")

    assert has_element?(view, "#leg-road-#{leg.id}", "Buscando a estrada")
    refute has_element?(view, "#retry-route-#{leg.id}")

    # The road service could not be reached (Overlander.Trips.RouteLeg).
    Repo.update_all(from(l in Leg, where: l.id == ^leg.id), set: [route_failed_key: key])
    send(view.pid, {:routed, leg.id})

    assert has_element?(view, "#leg-road-#{leg.id}", "Não foi possível falar com o serviço")
    # Its own "not reached" icon, not the clock that means late (#230).
    assert has_element?(view, "#leg-road-#{leg.id} .hero-signal-slash-mini")
    refute has_element?(view, "#leg-road-#{leg.id} .hero-clock-mini")

    assert has_element?(
             view,
             "#retry-route-#{leg.id}[aria-describedby=leg-road-#{leg.id}]",
             "Tentar de novo agora"
           )

    Repo.delete_all(Oban.Job)
    view |> element("#retry-route-#{leg.id}") |> render_click()
    assert_enqueued(worker: RouteLeg, args: %{leg_id: leg.id})
    assert has_element?(view, "#leg-road-#{leg.id}", "Buscando a estrada")
    refute has_element?(view, "#retry-route-#{leg.id}")

    # Found while a stop form is open: it shows, and what was typed stays.
    view |> element("#show-add-stop-#{leg.id}") |> render_click()

    view
    |> form("#add-stop-#{leg.id}", stop: %{name: "Meio digitado", coordinates: "-30.7, -20.5"})
    |> render_change()

    Repo.update_all(from(l in Leg, where: l.id == ^leg.id),
      set: [route: [[-30.5, -20.25], [-31.0, -21.0]], route_key: key, route_metres: 123_400]
    )

    Repo.update_all(from(l in Leg, where: l.id == ^leg.id), set: [route_seconds: 9_000])
    send(view.pid, {:routed, leg.id})

    assert has_element?(view, "#leg-road-#{leg.id}", "123 km · 2 h 30 min pela estrada")
    assert field(view, "add-stop-#{leg.id}", "name") == "Meio digitado"
    assert field(view, "add-stop-#{leg.id}", "coordinates") == "-30.7, -20.5"

    # The leg's map under the form follows the road.
    assert view
           |> element("#picker-add-#{leg.id}-map")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.attribute("data-route")
           |> hd()
           |> Jason.decode!()
           |> Map.fetch!("lines") == [[[-30.5, -20.25], [-31.0, -21.0]]]

    # OSRM's answer that there is no road says why and how to change it.
    {:ok, _} = Trips.update_item(scope, a, %{coordinates: "-30.6, -20.3"})
    leg = Repo.preload(Repo.get!(Leg, leg.id), :stops)

    Repo.update_all(from(l in Leg, where: l.id == ^leg.id),
      set: [route: nil, route_key: RoadRoute.key(leg.stops)]
    )

    send(view.pid, {:routed, leg.id})
    assert has_element?(view, "#leg-road-#{leg.id}", "Mova ou remova a parada")
    refute has_element?(view, "#retry-route-#{leg.id}")
  end

  test "a place's name fills the stop's name: a search result's, or the one found at a point",
       %{conn: conn, trip: trip, day: day} do
    FakeNominatim.start!(fn
      {:reverse, "-30.5", "-20.25"} ->
        {200, Jason.encode!(FakeNominatim.place("Farol Teste, Ilha Teste", "-30.5", "-20.25"))}

      {:reverse, _lat, _lon} ->
        {200, ~s({"error":"Unable to geocode"})}

      _query ->
        long = Enum.map_join(1..30, ", ", &"Parte #{&1}")
        {200, Jason.encode!([FakeNominatim.place("Ilha Teste, " <> long, "-30.5", "-20.25")])}
    end)

    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-add-day-stop-#{day.id}") |> render_click()
    picker = "picker-add-day-#{day.id}"

    # Its own words: the search cache outlives each test.
    view |> form("##{picker}-search", q: "ilha das partes") |> render_submit()
    render_async(view, 2_000)

    # The result carries its name, cut to whole parts that fit a stop's name.
    pick = view |> element("##{picker}-places button") |> render()
    [name] = Regex.run(~r/&quot;name&quot;:&quot;([^&]*)&quot;/, pick, capture: :all_but_first)
    assert String.starts_with?(name, "Ilha Teste, Parte 1, Parte 2")
    assert String.length(name) <= 120
    assert name =~ ~r/Parte \d+$/

    # A point tapped on the map: the server finds its name for the hook.
    view |> element("##{picker}-map") |> render_hook("name_at", %{lat: -30.5, lon: -20.25})
    render_async(view, 2_000)

    assert_push_event(view, "stop-map:name", %{
      id: "picker-add-day-" <> _,
      lat: -30.5,
      lon: -20.25,
      name: "Farol Teste, Ilha Teste"
    })

    refute has_element?(view, "##{picker}-naming")

    # Nowhere with a name (at sea): the owner is asked to type one.
    view |> element("##{picker}-map") |> render_hook("name_at", %{lat: -40, lon: -25})
    render_async(view, 2_000)
    assert has_element?(view, "##{picker}-naming[role=status]", "digite um")
    refute_push_event(view, "stop-map:name", _)

    # Anything but numbers is ignored.
    view |> element("##{picker}-map") |> render_hook("name_at", %{lat: "x", lon: nil})
    assert has_element?(view, "##{picker}-naming")

    # The notice goes with the next search, or the next stop added.
    view |> form("##{picker}-search", q: "ilha das partes") |> render_submit()
    render_async(view, 2_000)
    refute has_element?(view, "##{picker}-naming")

    view |> element("##{picker}-map") |> render_hook("name_at", %{lat: -40, lon: -25})
    render_async(view, 2_000)
    assert has_element?(view, "##{picker}-naming")

    view
    |> form("#add-stop-day-#{day.id}", stop: %{name: "Ilha Teste", coordinates: "-40, -25"})
    |> render_submit()

    refute has_element?(view, "##{picker}-naming")
  end
end
