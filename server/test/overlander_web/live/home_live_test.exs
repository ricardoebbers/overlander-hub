defmodule OverlanderWeb.HomeLiveTest do
  use OverlanderWeb.ConnCase, async: true

  import Overlander.EnvelopeFixtures
  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.Telemetry
  alias Overlander.Trips

  setup %{conn: conn} do
    {owner, _} = owner_fixture()
    scope = Scope.for_user(owner)

    trip = trip_fixture(scope, %{name: "Viagem teste", departure_date: Date.utc_today()})
    {:ok, day} = Trips.add_day(scope, trip, %{title: "Dia teste"})
    {:ok, leg} = Trips.add_leg(scope, day, %{name: "Trecho teste"})

    {:ok, _} =
      Trips.add_stop(
        scope,
        leg,
        stop_attrs(%{name: "Posto Teste", coordinates: "-30.4321, -20.1234"})
      )

    {:ok, _} = Trips.start_trip(scope, trip, DateTime.add(DateTime.utc_now(), -1, :hour))

    phone(-31.2345, -21.6789, 40 * 60)
    phone(-30.5123, -20.2468, 30)

    {reader, _} = reader_fixture(owner, "custom", "Pessoa Teste")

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

  describe "a reader" do
    setup %{conn: conn, reader: reader}, do: %{conn: log_in(conn, reader)}

    test "sees what the owner sees: the latest exact position, stop names and live cards",
         %{conn: conn} do
      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{
            "source" => "bluetti",
            "type" => "bluetti.status",
            "ts" => ts_ago(5),
            "data" => %{"soc_pct" => 64}
          })
        )

      {:ok, view, _html} = live(conn, ~p"/")

      assert map_data(view) == %{
               "position" => %{"lat" => -30.5123, "lon" => -20.2468},
               "stops" => [[-30.4321, -20.1234]],
               "lines" => [[[-30.4321, -20.1234]]]
             }

      assert has_element?(view, "#dashboard-band", "Viagem teste")
      assert has_element?(view, "#dashboard-band", "Dia 1")
      assert has_element?(view, "#dashboard-route", "Trecho teste")
      assert has_element?(view, "#dashboard-route", "Posto Teste")
      assert has_element?(view, "#card-bluetti", "64 %")
      assert has_element?(view, "#card-iphone", "77 %")
      refute has_element?(view, "a[href='/health']")

      # A newer point shows on the next reload.
      phone(-30.6012, -20.3012, 1)
      send(view.pid, :refresh)
      assert %{"position" => %{"lat" => -30.6012}} = map_data(view)
    end

    test "still cannot open the owner's pages", %{conn: conn} do
      for path <- [~p"/health", ~p"/today", ~p"/trips", ~p"/people", ~p"/alerts"] do
        assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
      end
    end
  end

  test "the owner sees the position, the stop names and their own links", %{
    conn: conn,
    owner: owner
  } do
    {:ok, view, _html} = live(log_in(conn, owner), ~p"/")

    assert %{"position" => %{"lat" => -30.5123, "lon" => -20.2468}} = map_data(view)
    assert has_element?(view, "#dashboard-route", "Posto Teste")
    assert has_element?(view, "a[href='/health']")
  end

  test "the band says whether anything is wrong, by icon and word, and what", %{
    conn: conn,
    owner: owner
  } do
    {:ok, view, _html} = live(log_in(conn, owner), ~p"/")

    # The phone reported 30 s ago; the other cards were never seen.
    assert has_element?(view, "#dashboard-band[data-level=green] .hero-check-circle-mini")

    assert has_element?(
             view,
             "#dashboard-band",
             "Nada errado com carro, internet, energia ou celular"
           )

    # The power station, silent for far longer than its limit.
    {:ok, :inserted, _} =
      Telemetry.ingest(
        envelope(%{
          "source" => "bluetti",
          "type" => "bluetti.status",
          "ts" => ts_ago(3600),
          "data" => %{"soc_pct" => 64}
        })
      )

    send(view.pid, :refresh)
    assert has_element?(view, "#dashboard-band[data-level=red] .hero-x-circle-mini")
    assert has_element?(view, "#dashboard-band", "Sem enviar: Energia")
  end

  test "without a trip in progress the band says so", %{conn: conn, owner: owner} do
    Overlander.Repo.update_all(Overlander.Trips.Trip, set: [state: "finished"])

    {:ok, view, _html} = live(log_in(conn, owner), ~p"/")

    assert has_element?(view, "#dashboard-band", "Nenhuma viagem em andamento")
    refute has_element?(view, "#dashboard-route")
  end
end
