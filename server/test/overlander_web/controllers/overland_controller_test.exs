defmodule OverlanderWeb.OverlandControllerTest do
  use OverlanderWeb.ConnCase, async: true

  import Ecto.Query
  import ExUnit.CaptureLog

  alias Overlander.Repo
  alias Overlander.Telemetry.IngestToken
  alias Overlander.Telemetry.IngestTokens
  alias Overlander.Telemetry.Overland
  alias Overlander.Telemetry.Reading

  @fixture Path.expand("../../../../contracts/examples/overland/batch.json", __DIR__)

  setup do
    {:ok, raw, token} = IngestTokens.create("Test phone", "test-phone")
    batch = @fixture |> File.read!() |> JSON.decode!()
    %{raw: raw, token: token, batch: batch}
  end

  defp post_batch(conn, path \\ ~p"/api/overland", body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, JSON.encode!(body))
  end

  defp authed(conn, raw), do: put_req_header(conn, "authorization", "Bearer " <> raw)

  defp readings do
    Repo.all(from r in Reading, order_by: r.seq)
  end

  describe "authentication" do
    test "401 without a token", %{conn: conn, batch: batch} do
      conn = post_batch(conn, batch)

      assert %{"error" => _} = json_response(conn, 401)
      assert get_resp_header(conn, "www-authenticate") == ["Bearer"]
      assert readings() == []
    end

    test "401 with an unknown token", %{conn: conn, batch: batch} do
      conn = conn |> authed("not-a-real-token") |> post_batch(batch)

      assert json_response(conn, 401)
      assert readings() == []
    end

    test "401 with a non-Bearer authorization and no query token", %{
      conn: conn,
      raw: raw,
      batch: batch
    } do
      conn =
        conn
        |> put_req_header("authorization", "Basic " <> raw)
        |> post_batch(batch)

      assert json_response(conn, 401)
    end

    test "401 with a revoked token, in the header or the query", %{
      conn: conn,
      raw: raw,
      token: token,
      batch: batch
    } do
      {:ok, _} = IngestTokens.revoke(token)

      assert conn |> authed(raw) |> post_batch(batch) |> json_response(401)

      assert build_conn()
             |> post_batch(~p"/api/overland?token=#{raw}", batch)
             |> json_response(401)

      assert readings() == []
    end

    test "accepts the token as a ?token= query parameter", %{conn: conn, raw: raw, batch: batch} do
      conn = post_batch(conn, ~p"/api/overland?token=#{raw}", batch)

      assert json_response(conn, 200) == %{"result" => "ok"}
      assert length(readings()) == 3
    end

    test "the Bearer scheme is case-insensitive and records last use", %{
      conn: conn,
      raw: raw,
      token: token,
      batch: batch
    } do
      conn = conn |> put_req_header("authorization", "bearer " <> raw) |> post_batch(batch)

      assert json_response(conn, 200) == %{"result" => "ok"}
      assert %DateTime{} = Repo.get!(IngestToken, token.id).last_used_at
    end
  end

  describe "create" do
    test "stores one iphone.location reading per point", %{
      conn: conn,
      raw: raw,
      token: token,
      batch: batch
    } do
      conn = conn |> authed(raw) |> post_batch(batch)

      assert json_response(conn, 200) == %{"result" => "ok"}
      assert [first, second, third] = readings()

      for reading <- [first, second, third] do
        assert reading.source == "iphone"
        assert reading.type == "iphone.location"
        assert reading.device == "test-phone"
        assert reading.stream == token.stream
        assert reading.contract_version == 1
        assert reading.seq == DateTime.to_unix(reading.ts, :millisecond)
      end

      assert first.ts == ~U[2026-12-01 14:00:00.000000Z]
      assert first.seq == 1_796_133_600_000

      assert first.data == %{
               "lat" => -41.20457,
               "lon" => -121.40312,
               "altitude_m" => 12.5,
               "speed_kmh" => 90.0,
               "accuracy_m" => 5,
               "motion" => ["driving"],
               "battery_pct" => 83,
               "battery_state" => "unplugged"
             }
    end

    test "converts offset timestamps to UTC", %{conn: conn, raw: raw, batch: batch} do
      conn |> authed(raw) |> post_batch(batch)

      second = Enum.at(readings(), 1)
      assert second.ts == ~U[2026-12-01 14:00:05.250000Z]
      assert second.seq == 1_796_133_605_250
    end

    test "leaves out an unknown (negative) speed and maps the battery", %{
      conn: conn,
      raw: raw,
      batch: batch
    } do
      conn |> authed(raw) |> post_batch(batch)

      [_, second, third] = readings()

      refute Map.has_key?(second.data, "speed_kmh")
      assert second.data["battery_pct"] == 82
      assert second.data["battery_state"] == "charging"
      assert second.data["motion"] == ["driving", "stationary"]

      assert third.data["speed_kmh"] == 0.0
      assert third.data["battery_pct"] == 100
      assert third.data["battery_state"] == "full"
      assert third.data["motion"] == []
    end

    test "a resent batch stores nothing new and is still acknowledged", %{
      conn: conn,
      raw: raw,
      batch: batch
    } do
      assert conn |> authed(raw) |> post_batch(batch) |> json_response(200)
      before = readings()

      retry = build_conn() |> authed(raw) |> post_batch(batch)

      assert json_response(retry, 200) == %{"result" => "ok"}
      assert readings() == before
    end

    test "skips points that can never be stored and keeps the rest", %{
      conn: conn,
      raw: raw,
      batch: batch
    } do
      [good | _] = batch["locations"]

      bad = [
        put_in(good, ["properties", "timestamp"], "yesterday-ish"),
        Map.delete(good, "properties"),
        put_in(good, ["geometry", "coordinates"], [-121.4, 123.0]),
        "not a feature"
      ]

      batch = Map.update!(batch, "locations", &(bad ++ &1))

      log =
        capture_log(fn ->
          conn = conn |> authed(raw) |> post_batch(batch)
          assert json_response(conn, 200) == %{"result" => "ok"}
        end)

      assert length(readings()) == 3
      assert log =~ "skipped point 0"
      assert log =~ "skipped point 3"
    end

    test "two points with the same millisecond are one reading", %{
      conn: conn,
      raw: raw,
      batch: batch
    } do
      [good | _] = batch["locations"]
      same_instant = put_in(good, ["properties", "timestamp"], "2026-12-01T16:00:00.000+02:00")
      batch = Map.put(batch, "locations", [good, same_instant])

      assert conn |> authed(raw) |> post_batch(batch) |> json_response(200)
      assert length(readings()) == 1
    end

    test "an empty batch is acknowledged", %{conn: conn, raw: raw} do
      conn = conn |> authed(raw) |> post_batch(%{"locations" => []})

      assert json_response(conn, 200) == %{"result" => "ok"}
    end

    test "rejects a batch over the size limit without storing it", %{
      conn: conn,
      raw: raw,
      batch: batch
    } do
      [good | _] = batch["locations"]
      too_many = List.duplicate(good, Overland.max_batch() + 1)

      conn = conn |> authed(raw) |> post_batch(%{"locations" => too_many})

      assert %{"max" => 1000} = json_response(conn, 413)
      assert readings() == []
    end

    test "400 when the body has no locations array", %{conn: conn, raw: raw} do
      conn = conn |> authed(raw) |> post_batch(%{"locations" => "nope"})

      assert %{"error" => _} = json_response(conn, 400)
    end
  end
end
