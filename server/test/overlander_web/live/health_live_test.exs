defmodule OverlanderWeb.HealthLiveTest do
  # Not async: readings other tests ingest reach the board through the
  # global PubSub topic and would open its refresh window.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.EnvelopeFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Health.Tile
  alias Overlander.Telemetry
  alias OverlanderWeb.HealthLive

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

  test "age text" do
    assert HealthLive.age_text(%Tile{source: "x", status: :never}) == "sem dados"

    assert HealthLive.age_text(%Tile{source: "x", status: :fresh, age_seconds: 12}) ==
             "visto há 12 s"

    assert HealthLive.age_text(%Tile{source: "x", status: :stale, age_seconds: 300}) ==
             "visto há 5 min"

    assert HealthLive.age_text(%Tile{source: "x", status: :stale, age_seconds: 7200}) ==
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
