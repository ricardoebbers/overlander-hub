defmodule OverlanderWeb.HealthLiveTest do
  use OverlanderWeb.ConnCase, async: true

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

  test "age text" do
    assert HealthLive.age_text(%Tile{source: "x", status: :never}) == "sem dados"

    assert HealthLive.age_text(%Tile{source: "x", status: :fresh, age_seconds: 12}) ==
             "visto há 12 s"

    assert HealthLive.age_text(%Tile{source: "x", status: :stale, age_seconds: 300}) ==
             "visto há 5 min"

    assert HealthLive.age_text(%Tile{source: "x", status: :stale, age_seconds: 7200}) ==
             "visto há 2 h"
  end
end
