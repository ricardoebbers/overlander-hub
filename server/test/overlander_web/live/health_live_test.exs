defmodule OverlanderWeb.HealthLiveTest do
  # Not async: readings other tests ingest reach the board through the
  # global PubSub topic and would open its refresh window.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.EnvelopeFixtures
  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  # Its connect, push and assert_reply clash with ConnTest's, Plug.Conn's
  # and LiveViewTest's, so those are called by their full name.
  require Phoenix.ChannelTest
  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_push: 2, refute_push: 2]

  alias Overlander.Accounts.Scope
  alias Overlander.Health.RestartRequest
  alias Overlander.Health.Tile
  alias Overlander.Repo
  alias Overlander.Telemetry
  alias Overlander.Telemetry.IngestTokens
  alias Overlander.Trips
  alias OverlanderWeb.CoreComponents

  setup :log_in_owner

  test "renders one tile per source and updates when a reading arrives", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/health")

    for source <- Overlander.Health.tile_sources() do
      assert html =~ ~s(id="tile-#{source}")
    end

    assert has_element?(view, ~s(#tile-obd[data-status="never"]))

    {:ok, :inserted, _} =
      Telemetry.ingest(envelope(%{"ts" => ts_ago(1), "data" => %{"speed_kmh" => 64}}))

    assert render(view) =~ "64 km/h"
    assert has_element?(view, ~s(#tile-obd[data-status="fresh"]))
  end

  test "a burst of readings reloads the board once, and the last one still shows up", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/health")
    count_reading_queries(view.pid)

    for speed <- 61..65 do
      {:ok, :inserted, _} =
        Telemetry.ingest(envelope(%{"ts" => ts_ago(1), "data" => %{"speed_kmh" => speed}}))
    end

    # The view has handled every reading once :sys.get_state/1 returns. Which
    # speed that one reload saw depends on how far the inserts had got.
    _ = :sys.get_state(view.pid)
    assert reading_queries() == 1

    # The end of the one-second window, without waiting for it.
    send(view.pid, :refresh_window_over)

    _ = :sys.get_state(view.pid)
    assert reading_queries() == 1
    assert has_element?(view, "#tile-obd", "65 km/h")
  end

  describe "status band" do
    test "is grey with no data, and red with the reason and next step of a stopped source", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(view, ~s(#health-band[data-level="grey"]), "Nenhuma fonte")

      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))

      assert has_element?(view, ~s(#health-band[data-level="red"]), "Carro (OBD)")
      assert has_element?(view, ~s(#tile-obd[data-level="red"]), "Parou de enviar")
      assert has_element?(view, "#tile-obd", "adaptador OBD")
      assert has_element?(view, ~s(#tile-hub[data-level="grey"]))
      refute has_element?(view, "#tile-hub", "Confira")
    end

    test "a late phone is yellow and a fresh one green", %{conn: conn} do
      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{"source" => "iphone", "type" => "iphone.location", "ts" => ts_ago(400)})
        )

      {:ok, view, _html} = live(conn, ~p"/health")
      assert has_element?(view, ~s(#health-band[data-level="yellow"]), "Celular")
      assert has_element?(view, ~s(#tile-iphone[data-level="yellow"]), "Overland")

      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{"source" => "iphone", "type" => "iphone.location", "ts" => ts_ago(1)})
        )

      assert has_element?(view, ~s(#health-band[data-level="green"]))
      assert has_element?(view, ~s(#tile-iphone[data-level="green"]))
    end

    test "names every source stopped and every source late, and a problem's next step follows it",
         %{conn: conn} do
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))

      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{"source" => "iphone", "type" => "iphone.location", "ts" => ts_ago(400)})
        )

      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(view, ~s(#health-band[data-level="red"]), "Sem enviar: Carro (OBD)")
      assert has_element?(view, "#health-band", "Com atraso: Celular")
      # Right under the band, the worst tile with its reason and next step, across the row.
      assert has_element?(view, "#health-tiles > li:first-child#tile-obd.col-span-full")
      assert has_element?(view, "#tile-obd", "adaptador OBD")
    end

    test "the owner says the car is at the hotel and its sources turn grey", %{conn: conn} do
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))
      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(view, ~s(#expected-driving[aria-pressed="true"]))
      assert has_element?(view, ~s(#tile-obd[data-level="red"]))

      view |> element("#expected-hotel") |> render_click()

      assert has_element?(view, ~s(#expected-hotel[aria-pressed="true"]))
      assert has_element?(view, ~s(#expected-driving[aria-pressed="false"]))
      assert has_element?(view, ~s(#tile-obd[data-level="grey"]), "Desligado no hotel")
      assert has_element?(view, ~s(#health-band[data-level="grey"]))
      assert Overlander.Health.expected_state() == "hotel"
    end
  end

  describe "tiles at a glance" do
    test "red, then yellow, then green; grey sources share one row of outlined statuses", %{
      conn: conn
    } do
      for {source, type, ago, data} <- [
            {"bluetti", "bluetti.status", 1, %{"soc_pct" => 64}},
            {"obd", "obd.speed", 600, %{"speed_kmh" => 87}},
            {"iphone", "iphone.location", 400, %{}}
          ] do
        {:ok, :inserted, _} =
          Telemetry.ingest(
            envelope(%{"source" => source, "type" => type, "ts" => ts_ago(ago), "data" => data})
          )
      end

      {:ok, view, _html} = live(conn, ~p"/health")

      assert view
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query("#health-tiles > li")
             |> LazyHTML.attribute("id") == ["tile-obd", "tile-iphone", "tile-bluetti"]

      # Each status has an icon and a word as well as a colour.
      assert has_element?(view, "#tile-obd .hero-x-circle-mini")
      assert has_element?(view, "#tile-obd", "Parada")
      assert has_element?(view, "#tile-iphone .hero-clock-mini")
      assert has_element?(view, "#tile-iphone", "Atrasada")
      assert has_element?(view, "#tile-bluetti .hero-check-circle-mini")
      assert has_element?(view, "#tile-bluetti", "OK")

      assert has_element?(view, ~s(#health-grey #tile-hub[data-level="grey"] .hero-minus-circle))
      assert has_element?(view, "#health-grey #tile-hub", "Nunca vista")
      refute has_element?(view, "#health-tiles #tile-hub")

      # A source off on purpose that still reports keeps its current value.
      view |> element("#expected-hotel") |> render_click()
      assert has_element?(view, "#health-grey #tile-bluetti", "Desligado no hotel")
      assert has_element?(view, "#health-grey #tile-bluetti", "64 %")
    end
  end

  describe "database backup" do
    setup do
      on_exit(fn -> :persistent_term.erase(Overlander.Backup) end)
    end

    test "is grey, not red, where backups do not run", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(view, ~s(#backup[data-level="grey"]), "não está configurado")
    end

    test "shows the latest day, then yellow with the error, then red", %{conn: conn} do
      today = Date.utc_today()
      yesterday = Date.add(today, -1)
      status = %{latest: today, error: nil, started_on: yesterday}
      :persistent_term.put(Overlander.Backup, status)

      {:ok, view, _html} = live(conn, ~p"/health")
      assert has_element?(view, ~s(#backup[data-level="green"]), "em dia")
      assert has_element?(view, "#backup", Calendar.strftime(today, "%d/%m/%Y"))

      :persistent_term.put(Overlander.Backup, %{
        status
        | latest: yesterday,
          error: "uploading answered 403"
      })

      send(view.pid, :reage)
      assert has_element?(view, ~s(#backup[data-level="yellow"]), "última tentativa falhou")
      assert has_element?(view, "#backup", "uploading answered 403")

      :persistent_term.put(Overlander.Backup, %{status | latest: Date.add(today, -2)})
      send(view.pid, :reage)
      assert has_element?(view, ~s(#backup[data-level="red"]), "nenhum há mais de um dia")
    end
  end

  describe "restart on the car hub (ADR 0023)" do
    # A fake hub: the real socket and channel, driven by Phoenix.ChannelTest.
    # Pushes to the hub arrive in this test process.
    defp connect_hub(device \\ "test-hub") do
      {:ok, raw, _token} = IngestTokens.create("Hub de teste", device)

      {:ok, socket} =
        Phoenix.ChannelTest.connect(OverlanderWeb.HubSocket, %{},
          connect_info: %{auth_token: raw}
        )

      {:ok, _reply, socket} = subscribe_and_join(socket, "readings", %{})
      socket
    end

    defp hub_reply(hub, id, result) do
      ref =
        Phoenix.ChannelTest.push(hub, "restart_reply", %{"v" => 1, "id" => id, "result" => result})

      Phoenix.ChannelTest.assert_reply(ref, :ok)
    end

    test "a red hub source has the button; green, grey and the phone do not", %{conn: conn} do
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"source" => "imu", "ts" => ts_ago(1)}))

      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{"source" => "iphone", "type" => "iphone.location", "ts" => ts_ago(3600)})
        )

      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(view, ~s(#tile-obd[data-level="red"] #restart-obd), "Reiniciar")
      assert has_element?(view, ~s(#tile-iphone[data-level="red"]))
      refute has_element?(view, "#restart-iphone")
      refute has_element?(view, "#restart-imu")
      refute has_element?(view, "#restart-bluetti")
      refute has_element?(view, "#restart-requests")
    end

    test "the hub is asked, replies ok, and the tile says when the source came back", %{
      conn: conn
    } do
      hub = connect_hub()
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))
      {:ok, view, _html} = live(conn, ~p"/health")

      view |> element("#restart-obd") |> render_click()

      assert_push "restart", %{"v" => 1, "id" => id, "target" => "obd"}
      assert has_element?(view, ~s(#restart-status-obd[data-outcome="asked"]), "Reinício pedido")
      assert has_element?(view, ~s(#restart-request-#{id}[data-outcome="asked"]), "Dono")

      hub_reply(hub, id, "ok")
      assert has_element?(view, ~s(#restart-status-obd[data-outcome="restarted"]))

      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(0)}))
      assert has_element?(view, ~s(#tile-obd[data-level="green"]))
      assert has_element?(view, ~s(#restart-status-obd[data-outcome="back"]), "Voltou")
      assert has_element?(view, ~s(#restart-request-#{id}[data-outcome="back"]))
      # Green: no button any more.
      refute has_element?(view, "#restart-obd")
    end

    test "the hub's tile restarts the uplink, and the reply says when it runs no such source",
         %{conn: conn} do
      hub = connect_hub()

      {:ok, :inserted, _} =
        Telemetry.ingest(
          envelope(%{"source" => "hub", "type" => "heartbeat", "ts" => ts_ago(3600)})
        )

      {:ok, view, _html} = live(conn, ~p"/health")
      view |> element("#restart-hub") |> render_click()

      assert_push "restart", %{"id" => id, "target" => "uplink"}
      hub_reply(hub, id, "unknown_source")

      assert has_element?(
               view,
               ~s(#restart-status-hub[data-outcome="unknown_source"]),
               "nada foi reiniciado"
             )
    end

    test "a double click is one request", %{conn: conn} do
      _hub = connect_hub()
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))
      {:ok, view, _html} = live(conn, ~p"/health")

      view |> element("#restart-obd") |> render_click()
      html = view |> element("#restart-obd") |> render_click()

      assert_push "restart", %{"target" => "obd"}
      refute_push "restart", _
      assert html =~ "há menos de um minuto"
      assert Repo.aggregate(RestartRequest, :count) == 1
    end

    test "without a connected hub it says so and sends nothing", %{conn: conn} do
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))
      {:ok, view, _html} = live(conn, ~p"/health")

      html = view |> element("#restart-obd") |> render_click()

      assert html =~ "não está conectado"
      refute has_element?(view, "#restart-status-obd")
      refute has_element?(view, "#restart-requests")
    end

    test "a request with no fresh reading within the minute says so", %{conn: conn, owner: owner} do
      {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"ts" => ts_ago(600)}))

      Repo.insert!(%RestartRequest{
        id: Ecto.UUID.generate(),
        device: "test-hub",
        source: "obd",
        target: "obd",
        user_id: owner.id,
        result: "ok",
        inserted_at: DateTime.add(DateTime.utc_now(), -90)
      })

      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(
               view,
               ~s(#restart-status-obd[data-outcome="not_back"]),
               "Nenhuma leitura nova"
             )

      # A minute has passed, so it can be asked again.
      assert has_element?(view, "#restart-obd")
    end
  end

  describe "ingest tokens" do
    test "lists name, device, dates and state, never the secret or its hash", %{conn: conn} do
      {:ok, used_raw, used} = IngestTokens.create("Telefone teste", "iphone")
      {:ok, _} = IngestTokens.verify(used_raw)
      {:ok, unused_raw, unused} = IngestTokens.create("Hub teste", "pi4-a")
      {:ok, _raw, revoked} = IngestTokens.create("Cartão antigo", "pi4-a")
      {:ok, _} = IngestTokens.revoke(revoked)

      {:ok, view, html} = live(conn, ~p"/health")

      assert has_element?(view, ~s(#token-#{used.id}[data-status="active"]), "Telefone teste")
      assert has_element?(view, "#token-#{used.id}", "iphone")
      assert has_element?(view, "#token-#{used.id}", "criado em")
      assert has_element?(view, "#token-#{used.id}", "usado por último em")
      assert has_element?(view, "#token-#{unused.id}", "ainda não usado")
      assert has_element?(view, ~s(#token-#{revoked.id}[data-status="revoked"]), "revogado em")
      # Revoked on purpose is off, not a failure (#230): grey, with its icon.
      assert has_element?(view, "#token-#{revoked.id} .hero-minus-circle")
      refute has_element?(view, "#token-#{revoked.id} .text-error")
      assert has_element?(view, "#token-#{used.id} button", "Revogar")
      assert has_element?(view, "#token-#{used.id} button .hero-trash")
      refute has_element?(view, "#token-#{revoked.id} button")

      for token <- [used, unused, revoked], secret <- [used_raw, unused_raw] do
        refute html =~ secret
        refute html =~ Base.encode16(token.token_hash, case: :lower)
        refute html =~ Base.encode16(token.token_hash)
        refute html =~ Base.encode64(token.token_hash)
        refute html =~ Base.url_encode64(token.token_hash, padding: false)
      end
    end

    test "the owner revokes a token and the device can no longer send", %{conn: conn} do
      {:ok, raw, token} = IngestTokens.create("Telefone teste", "iphone")
      {:ok, view, _html} = live(conn, ~p"/health")

      view |> element("#token-#{token.id} button", "Revogar") |> render_click()

      assert has_element?(view, ~s(#token-#{token.id}[data-status="revoked"]), "revogado em")
      assert :error = IngestTokens.verify(raw)
    end

    test "the section is absent when there are no tokens", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/health")
      refute has_element?(view, "#ingest-tokens")
      refute has_element?(view, "#health-admin")
    end

    test "come after the glance content, closed until opened", %{conn: conn} do
      {:ok, _raw, token} = IngestTokens.create("Telefone teste", "iphone")
      {:ok, view, _html} = live(conn, ~p"/health")

      assert has_element?(view, "details#health-admin:not([open]) #token-#{token.id}")
      assert has_element?(view, "#expected-state ~ #backup ~ details#health-admin:last-child")
    end
  end

  describe "documents for border days ahead" do
    setup %{owner: owner} do
      %{scope: Scope.for_user(owner)}
    end

    test "lists a border day ahead whose documents are missing or short", %{
      conn: conn,
      scope: scope
    } do
      {:ok, view, _html} = live(conn, ~p"/health")
      refute has_element?(view, "#document-gaps")

      tomorrow = Date.add(Date.utc_today(), 1)

      trip =
        trip_fixture(scope, %{
          name: "Viagem teste",
          departure_date: tomorrow
        })

      {:ok, day} = Trips.add_day(scope, trip, %{is_border_day: true})
      {:ok, _} = Trips.add_requirement(scope, day, %{document_kind: "Passaporte"})
      {:ok, _} = Trips.add_requirement(scope, day, %{document_kind: "Seguro"})

      {:ok, _} =
        Trips.add_document(scope, trip, %{owner: "car", kind: "Seguro", valid_until: tomorrow})

      {:ok, view, _html} = live(conn, ~p"/health")
      assert has_element?(view, "#document-gaps", "Passaporte: nenhum documento deste tipo")
      assert has_element?(view, ~s(#document-gaps a[href="/trips/#{trip.id}"]), "Viagem teste")
      refute has_element?(view, "#document-gaps", "Seguro")
      # A card with an amber status, like the backup's: no look of its own.
      assert has_element?(view, "#document-gaps .badge-warning .hero-clock-mini")
      refute has_element?(view, "#document-gaps.border-warning")
    end
  end

  test "a tile says once why it has no figure, and how old its reading is" do
    tile = fn attrs ->
      render_component(&CoreComponents.source_tile/1,
        id: "tile",
        title: "Carro",
        tile: struct!(Tile, Map.merge(%{source: "obd"}, attrs))
      )
    end

    never = tile.(%{status: :never, level: :grey, reason: :no_data})
    assert never =~ "Nunca vista"
    refute never =~ "—"
    refute never =~ "sem dados"
    refute never =~ "visto"

    late = tile.(%{status: :stale, age_seconds: 300, level: :yellow, reason: :late})
    assert late =~ "Atrasada"
    assert late =~ "visto há 5 min"
    refute late =~ "—"

    fresh = tile.(%{status: :fresh, age_seconds: 12, headline: "64 km/h", level: :green})
    assert fresh =~ "64 km/h"
    assert fresh =~ "visto há 12 s"

    assert tile.(%{status: :stale, age_seconds: 7200, level: :red, reason: :stopped}) =~
             "visto há 2 h"
  end

  @doc false
  def handle_query(_event, _measurements, %{source: "readings"}, %{pid: pid, test: test}) do
    if self() == pid, do: send(test, :reading_query)
  end

  def handle_query(_event, _measurements, _metadata, _config), do: :ok

  # Tells the test about each query on readings that the LiveView process runs.
  defp count_reading_queries(pid) do
    id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(id, [:overlander, :repo, :query], &__MODULE__.handle_query/4, %{
        pid: pid,
        test: self()
      })

    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp reading_queries(count \\ 0) do
    receive do
      :reading_query -> reading_queries(count + 1)
    after
      0 -> count
    end
  end
end
