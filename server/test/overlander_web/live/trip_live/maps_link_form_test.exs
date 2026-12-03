defmodule OverlanderWeb.TripLive.MapsLinkFormTest do
  # Not async: the fake Nominatim and the fake short-link host change shared
  # config, and the search cache outlives each test: these search their own
  # words. Every link here is made up, its places named "Teste" and at sea.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.{FakeNominatim, FakeShortLink}
  alias Overlander.Trips

  setup :log_in_owner

  setup %{owner: owner} do
    scope = Scope.for_user(owner)
    trip = trip_fixture(scope)
    {:ok, day} = Trips.add_day(scope, trip)

    FakeNominatim.start!(fn
      "Ilha Mapa Teste" ->
        {200, Jason.encode!([FakeNominatim.place("Ilha Teste, Oceano", "-30.5", "-20.25")])}

      _ ->
        {200, "[]"}
    end)

    %{scope: scope, trip: trip, day: day}
  end

  @link "https://www.google.com/maps/dir/Ilha+Mapa+Teste/-31,-21/Recife+Nenhum+Teste/@-31,-21,8z"

  defp open(conn, trip, day) do
    {:ok, view, _} = live(conn, ~p"/trips/#{trip.id}")
    view |> element("#show-maps-link-#{day.id}") |> render_click()
    view
  end

  defp read(view, day, link) do
    view |> form("#maps-link-#{day.id}-paste", link: link) |> render_submit()
    # Names are looked up one per second.
    render_async(view, 5_000)
  end

  defp legs(scope, trip), do: hd(Trips.get_trip(scope, trip.id).days).legs

  test "shows the link's stops to check, then saves them as a leg in order",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    view = open(conn, trip, day)
    read(view, day, @link)
    id = "maps-link-#{day.id}"

    assert has_element?(view, ~s(##{id}-leg_name[value="Ilha Mapa Teste → Recife Nenhum Teste"]))
    assert has_element?(view, ~s(##{id}-stop-0_coordinates[value="-30.5, -20.25"]))
    assert has_element?(view, "##{id}-found-0", "Ilha Teste, Oceano")
    assert has_element?(view, ~s(##{id}-stop-1_coordinates[value="-31.0, -21.0"]))
    refute has_element?(view, "##{id}-unplaced-1")
    # Not found: listed with no position, never a guessed one.
    assert has_element?(view, "##{id}-stop-2_coordinates")
    refute has_element?(view, "##{id}-stop-2_coordinates[value]:not([value=''])")
    assert has_element?(view, "##{id}-unplaced-2", "Não encontrado no mapa")
    assert legs(scope, trip) == []

    # A forgotten position is an error on its row; nothing is saved.
    view
    |> form("##{id}-preview", %{
      "leg" => %{"name" => "Do link"},
      "stops" => %{
        "0" => %{"name" => "Ilha", "coordinates" => "-30.5, -20.25"},
        "1" => %{"name" => "Boia", "coordinates" => "-31, -21"},
        "2" => %{"name" => "Farol Teste", "coordinates" => ""}
      }
    })
    |> render_submit()

    assert has_element?(view, "##{id}-row-2 .text-error")
    assert legs(scope, trip) == []

    view
    |> form("##{id}-preview", %{
      "stops" => %{"2" => %{"name" => "Farol Teste", "coordinates" => "-32, -22"}}
    })
    |> render_submit()

    assert [%{name: "Do link", stops: stops}] = legs(scope, trip)

    assert Enum.map(stops, &{&1.name, &1.kind, &1.lat}) == [
             {"Ilha", "start", -30.5},
             {"Boia", "rest", -31.0},
             {"Farol Teste", "end", -32.0}
           ]

    refute has_element?(view, "##{id}")
    assert has_element?(view, "#flash-info", "Trecho criado")
  end

  test "a stop left out is not saved; leaving out all of them is refused",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    view = open(conn, trip, day)
    read(view, day, @link)
    id = "maps-link-#{day.id}"

    view
    |> form("##{id}-preview", %{
      "stops" => %{
        "0" => %{"skip" => "true"},
        "1" => %{"skip" => "true"},
        "2" => %{"skip" => "true"}
      }
    })
    |> render_submit()

    assert has_element?(view, "##{id}-error", "Mantenha pelo menos uma parada")
    assert legs(scope, trip) == []

    view
    |> form("##{id}-preview", %{
      "stops" => %{"0" => %{"skip" => "false"}, "1" => %{"skip" => "false"}}
    })
    |> render_submit()

    assert [%{stops: [%{kind: "start", lat: -30.5}, %{kind: "end", lat: -31.0}]}] =
             legs(scope, trip)
  end

  test "a link that is not Google Maps, leads away from it or cannot be read is refused with a reason",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    FakeShortLink.start!(fn "/FakeLinkB2" -> FakeShortLink.redirect("https://example.com/x") end)
    view = open(conn, trip, day)
    error = "#maps-link-#{day.id}-error"

    read(view, day, "https://example.com/maps/dir/Ilha+Teste/Boia+Teste")
    assert has_element?(view, error, "Só links do Google Maps")

    read(view, day, "https://maps.app.goo.gl/FakeLinkB2")
    assert has_element?(view, error, "leva para fora do Google Maps")

    read(view, day, "https://www.google.com/maps/@-30.5,-20.25,8z")
    assert has_element?(view, error, "Não foi possível ler este link")

    # A forged event with something other than text is no link, not a crash.
    view |> element("#maps-link-#{day.id}-paste") |> render_submit(%{"link" => %{"x" => "y"}})
    render_async(view, 1_000)
    assert has_element?(view, error, "Só links do Google Maps")

    assert legs(scope, trip) == []
    view |> element("#maps-link-#{day.id}-paste button", "Cancelar") |> render_click()
    refute has_element?(view, "#maps-link-#{day.id}")
  end

  test "a late submit of another form is ignored; a day removed meanwhile closes the form",
       %{conn: conn, scope: scope, trip: trip, day: day} do
    view = open(conn, trip, day)
    render_hook(view, "create", %{"leg" => %{"name" => "Atrasado"}})
    assert has_element?(view, "#maps-link-#{day.id}-paste")

    read(view, day, @link)
    {:ok, _} = Trips.delete_item(scope, day)

    view
    |> form("#maps-link-#{day.id}-preview", %{"stops" => %{"2" => %{"skip" => "true"}}})
    |> render_submit()

    refute has_element?(view, "#maps-link-#{day.id}")
    assert Trips.get_trip(scope, trip.id).days == []
  end
end
