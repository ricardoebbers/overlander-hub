defmodule Overlander.TelemetryTest do
  use Overlander.DataCase, async: true

  import Overlander.EnvelopeFixtures

  alias Overlander.Telemetry
  alias Overlander.Telemetry.Reading

  describe "ingest_for/2" do
    test "stores a valid message and broadcasts it" do
      Telemetry.subscribe()
      env = envelope()

      assert {:ok, :inserted, %Reading{} = reading} =
               Telemetry.ingest_for(env["device"], env)

      assert reading.device == env["device"]
      assert reading.seq == env["seq"]
      assert reading.data == %{"speed_kmh" => 87}
      assert reading.contract_version == 1
      assert_receive {:reading, %Reading{id: id}} when id == reading.id
    end

    test "accepts a repeated (device, seq) once and reports the rest as duplicates" do
      env = envelope()

      assert {:ok, :inserted, _} = Telemetry.ingest_for(env["device"], env)
      assert {:ok, :duplicate, nil} = Telemetry.ingest_for(env["device"], env)
      assert Repo.aggregate(Reading, :count) == 1
    end

    test "the same seq from another device is a different reading" do
      env = envelope(%{"seq" => 7})
      other = envelope(%{"seq" => 7, "device" => "other-hub"})

      assert {:ok, :inserted, _} = Telemetry.ingest_for(env["device"], env)
      assert {:ok, :inserted, _} = Telemetry.ingest_for(other["device"], other)
    end

    test "a reinstalled device (new stream) restarting at seq 0 is not a duplicate" do
      before = envelope(%{"seq" => 0})
      reinstalled = envelope(%{"seq" => 0, "stream" => "ffff0000ffff0000"})

      assert {:ok, :inserted, _} = Telemetry.ingest_for(before["device"], before)

      assert {:ok, :inserted, _} =
               Telemetry.ingest_for(reinstalled["device"], reinstalled)
    end

    test "refuses an envelope that names another device" do
      env = envelope()

      assert {:error, {:not_from_device, "someone-else"}} =
               Telemetry.ingest_for("someone-else", env)

      assert {:error, {:not_from_device, "someone-else"}} =
               Telemetry.ingest_for("someone-else", [env])

      assert Repo.aggregate(Reading, :count) == 0
    end

    test "rejects envelopes that break the contract" do
      env = envelope(%{"seq" => -1})

      assert {:error, {:invalid_envelope, _}} =
               Telemetry.ingest_for(env["device"], env)
    end

    test "an envelope from a newer contract is early, not invalid" do
      env = envelope(%{"v" => 2})
      assert {:error, {:newer_contract, 2}} = Telemetry.ingest_for(env["device"], env)
      assert Repo.aggregate(Reading, :count) == 0
    end
  end

  describe "latest_by_source/1" do
    test "keeps only the newest reading per source" do
      for {source, ts} <- [{"obd", ts_ago(30)}, {"obd", ts_ago(5)}, {"bluetti", ts_ago(60)}] do
        {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"source" => source, "ts" => ts}))
      end

      latest = Telemetry.latest_by_source()

      assert Map.keys(latest) |> Enum.sort() == ["bluetti", "obd"]
      assert DateTime.diff(DateTime.utc_now(), latest["obd"].ts) in 4..7
    end

    test "with a moment, ignores readings taken after it" do
      for {source, ts} <- [{"obd", ts_ago(30)}, {"obd", ts_ago(5)}, {"bluetti", ts_ago(2)}] do
        {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"source" => source, "ts" => ts}))
      end

      latest = Telemetry.latest_by_source(DateTime.add(DateTime.utc_now(), -20, :second))

      assert Map.keys(latest) == ["obd"]
      assert DateTime.diff(DateTime.utc_now(), latest["obd"].ts) in 29..32
    end
  end
end
