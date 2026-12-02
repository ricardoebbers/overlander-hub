defmodule Overlander.TelemetryTest do
  use Overlander.DataCase, async: true

  import Overlander.EnvelopeFixtures

  alias Overlander.Telemetry
  alias Overlander.Telemetry.Reading

  describe "ingest_mqtt/2" do
    test "stores a valid message and broadcasts it" do
      Telemetry.subscribe()
      env = envelope()

      assert {:ok, :inserted, %Reading{} = reading} =
               Telemetry.ingest_mqtt(topic_for(env), JSON.encode!(env))

      assert reading.device == env["device"]
      assert reading.seq == env["seq"]
      assert reading.data == %{"speed_kmh" => 87}
      assert reading.contract_version == 1
      assert_receive {:reading, %Reading{id: id}} when id == reading.id
    end

    test "accepts a repeated (device, seq) once and reports the rest as duplicates" do
      env = envelope()
      payload = JSON.encode!(env)

      assert {:ok, :inserted, _} = Telemetry.ingest_mqtt(topic_for(env), payload)
      assert {:ok, :duplicate, nil} = Telemetry.ingest_mqtt(topic_for(env), payload)
      assert Repo.aggregate(Reading, :count) == 1
    end

    test "the same seq from another device is a different reading" do
      env = envelope(%{"seq" => 7})
      other = envelope(%{"seq" => 7, "device" => "other-hub"})

      assert {:ok, :inserted, _} = Telemetry.ingest_mqtt(topic_for(env), JSON.encode!(env))
      assert {:ok, :inserted, _} = Telemetry.ingest_mqtt(topic_for(other), JSON.encode!(other))
    end

    test "a reinstalled device (new stream) restarting at seq 0 is not a duplicate" do
      before = envelope(%{"seq" => 0})
      reinstalled = envelope(%{"seq" => 0, "stream" => "ffff0000ffff0000"})

      assert {:ok, :inserted, _} = Telemetry.ingest_mqtt(topic_for(before), JSON.encode!(before))

      assert {:ok, :inserted, _} =
               Telemetry.ingest_mqtt(topic_for(reinstalled), JSON.encode!(reinstalled))
    end

    test "rejects a topic that disagrees with the envelope" do
      env = envelope()

      assert {:error, {:topic_mismatch, _}} =
               Telemetry.ingest_mqtt("overlander/v1/someone-else/obd", JSON.encode!(env))

      assert Repo.aggregate(Reading, :count) == 0
    end

    test "rejects topics outside overlander/v1" do
      assert {:error, {:bad_topic, "elsewhere/v1/a/b"}} =
               Telemetry.ingest_mqtt("elsewhere/v1/a/b", "{}")
    end

    test "rejects payloads that are not JSON" do
      assert {:error, :invalid_json} = Telemetry.ingest_mqtt("overlander/v1/test-hub/obd", "nope")
    end

    test "rejects envelopes that break the contract" do
      env = envelope(%{"v" => 2})

      assert {:error, {:invalid_envelope, _}} =
               Telemetry.ingest_mqtt(topic_for(env), JSON.encode!(env))
    end
  end

  describe "latest_by_source/0" do
    test "keeps only the newest reading per source" do
      for {source, ts} <- [{"obd", ts_ago(30)}, {"obd", ts_ago(5)}, {"bluetti", ts_ago(60)}] do
        {:ok, :inserted, _} = Telemetry.ingest(envelope(%{"source" => source, "ts" => ts}))
      end

      latest = Telemetry.latest_by_source()

      assert Map.keys(latest) |> Enum.sort() == ["bluetti", "obd"]
      assert DateTime.diff(DateTime.utc_now(), latest["obd"].ts) in 4..7
    end
  end
end
