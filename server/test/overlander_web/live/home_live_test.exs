defmodule OverlanderWeb.HomeLiveTest do
  use OverlanderWeb.ConnCase, async: true

  import Overlander.EnvelopeFixtures
  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts
  alias Overlander.Accounts.Scope
  alias Overlander.Telemetry
  alias Overlander.Trips

  # Exact coordinates (open ocean) that a city-level reader 30 min behind
  # must never receive, in any form: the latest point, the earlier one and
  # the planned stop.
  @exact ["30.5123", "20.2468", "31.2345", "21.6789", "30.4321", "20.1234"]

  setup %{conn: conn} do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)

    # Day 1 is the day a view 30 min behind falls on.
    today = DateTime.utc_now() |> DateTime.add(-30, :minute) |> DateTime.to_date()
    trip = trip_fixture(scope, %{name: "Viagem teste", departure_date: today})
    {:ok, day} = Trips.add_day(scope, trip, %{title: "Dia teste"})
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho teste"})

    {:ok, _} =
      Trips.add_stop(
        scope,
        leg,
        stop_attrs(%{name: "Posto Teste", coordinates: "-30.4321, -20.1234"})
      )

    # Started before a reader 30 min behind looks, so they see it too.
    {:ok, _} = Trips.start_trip(scope, trip, DateTime.add(DateTime.utc_now(), -1, :hour))

    phone(-31.2345, -21.6789, 40 * 60)
    phone(-30.5123, -20.2468, 5 * 60)

    {reader, _} = reader_fixture(owner, "custom", "Pessoa Teste")

    {:ok, reader} =
      Accounts.update_profile(scope, reader, %{
        location_precision: "city",
        location_delay: "30min"
      })

    %{conn: conn, owner: owner, reader: reader}
  end

  defp phone(lat, lon, seconds_ago) do
    {:ok, :inserted, _} =
      Telemetry.ingest(
        envelope(%{
          "source" => "iphone",
          "device" => "iphone",
          "type" => "iphone.location",
          "ts" => ts_ago(seconds_ago),
          "data" => %{"lat" => lat, "lon" => lon, "battery_pct" => 77}
        })
      )
  end

  defp map_data(view) do
    view
    |> element("#dashboard-map")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("data-map")
    |> hd()
    |> Jason.decode!()
  end

  defp refute_exact(text) do
    for value <- @exact, do: refute(text =~ value, "#{value} leaked")
  end

  describe "a city-level reader 30 min behind" do
    setup %{conn: conn, reader: reader}, do: %{conn: log_in(conn, reader)}

    test "never receives the exact or live position: not in the page, the map data or the assigns",
         %{conn: conn} do
      refute_exact(conn |> get(~p"/") |> html_response(200))

      {:ok, view, html} = live(conn, ~p"/")
      refute_exact(html)

      # The earlier point's cell, not the latest point's (-30.55, -20.25).
      assert map_data(view) == %{
               "precision" => "city",
               "position" => %{"lat" => -31.25, "lon" => -21.65},
               "stops" => [[-30.45, -20.15]],
               "lines" => [[[-30.45, -20.15]]]
             }

      # A newer point and a reload still leave the live position out.
      phone(-30.5123, -20.2468, 1)
      send(view.pid, :refresh)
      html = render(view)
      refute_exact(html)
      refute html =~ "-30.55"
      refute_exact(inspect(:sys.get_state(view.pid).socket.assigns, limit: :infinity))
    end

    test "sees the band, the legs without stop names and the cards", %{conn: conn} do
      # Fresh 30 min ago, so it shows; a newer value would not.
      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{
            "source" => "bluetti",
            "type" => "bluetti.status",
            "ts" => ts_ago(30 * 60 + 20),
            "data" => %{"soc_pct" => 64}
          })
        )

      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{
            "source" => "bluetti",
            "type" => "bluetti.status",
            "ts" => ts_ago(5),
            "data" => %{"soc_pct" => 12}
          })
        )

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#dashboard-band", "Viagem teste")
      assert has_element?(view, "#dashboard-band", "Dia 1")
      assert has_element?(view, "#dashboard-view", "30 min atrás")
      assert has_element?(view, "#dashboard-view", "nível de cidade")
      assert has_element?(view, "#dashboard-route", "Trecho teste")
      refute has_element?(view, "#dashboard-route", "Posto Teste")
      assert has_element?(view, "#card-bluetti", "64 %")
      refute has_element?(view, "#card-bluetti", "12 %")
      # 10 min old at that moment: past its limit, so its value is hidden (PL-01).
      assert has_element?(view, "#card-iphone[data-level=yellow]", "40 min")
      refute has_element?(view, "#card-iphone", "77 %")
      assert has_element?(view, "#card-obd")
      refute has_element?(view, "a[href='/health']")
    end

    test "still cannot open the owner's pages", %{conn: conn} do
      for path <- [~p"/health", ~p"/trips", ~p"/people", ~p"/alerts"] do
        assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
      end
    end
  end

  test "the owner sees the exact, live position and the stop names", %{conn: conn, owner: owner} do
    {:ok, view, _html} = live(log_in(conn, owner), ~p"/")

    assert %{"precision" => "exact", "position" => %{"lat" => -30.5123, "lon" => -20.2468}} =
             map_data(view)

    assert has_element?(view, "#dashboard-route", "Posto Teste")
    assert has_element?(view, "#dashboard-view", "Ao vivo")
    assert has_element?(view, "a[href='/health']")
  end

  test "without a trip in progress the band says so", %{conn: conn, owner: owner} do
    Overlander.Repo.update_all(Overlander.Trips.Trip, set: [state: "finished"])

    {:ok, view, _html} = live(log_in(conn, owner), ~p"/")

    assert has_element?(view, "#dashboard-band", "Nenhuma viagem em andamento")
    refute has_element?(view, "#dashboard-route")
  end
end
