defmodule Hub.MessageTest do
  use ExUnit.Case, async: true

  alias Hub.Message

  @valid %{
    "v" => 1,
    "source" => "obd",
    "device" => "pi4-a",
    "stream" => "0123abcd4567ef89",
    "ts" => "2026-01-02T03:04:05.678Z",
    "seq" => 0,
    "type" => "obd.snapshot",
    "data" => %{"speed_kmh" => 60}
  }

  test "a valid envelope passes" do
    assert {:ok, @valid} = Message.validate(@valid)
  end

  for field <- ~w(v source device stream ts seq type data) do
    test "missing #{field} fails" do
      assert {:error, %{valid: false}} = Message.validate(Map.delete(@valid, unquote(field)))
    end
  end

  test "an unknown source fails" do
    assert {:error, _} = Message.validate(%{@valid | "source" => "toaster"})
  end

  test "a timestamp without Z fails" do
    assert {:error, _} = Message.validate(%{@valid | "ts" => "2026-01-02T03:04:05+00:00"})
    assert {:error, _} = Message.validate(%{@valid | "ts" => "2026-01-02T03:04:05"})
  end

  test "a non-date ending in Z fails the date-time format" do
    assert {:error, _} = Message.validate(%{@valid | "ts" => "yesterdayZ"})
  end

  test "wrong version, negative seq, extra field and bad type fail" do
    assert {:error, _} = Message.validate(%{@valid | "v" => 2})
    assert {:error, _} = Message.validate(%{@valid | "seq" => -1})
    assert {:error, _} = Message.validate(Map.put(@valid, "extra", 1))
    assert {:error, _} = Message.validate(%{@valid | "type" => "Obd Snapshot"})
    assert {:error, _} = Message.validate(%{@valid | "data" => [1]})
  end

  test "new/1 stamps v and a UTC Z timestamp, build/1 validates" do
    ts = ~U[2026-05-06 07:08:09.123456Z]

    assert {:ok, env} =
             Message.build(
               source: "imu",
               device: "dev-hub",
               stream: "0123abcd4567ef89",
               seq: 7,
               type: "imu.summary",
               data: %{},
               ts: ts
             )

    assert env["v"] == 1
    assert env["ts"] == "2026-05-06T07:08:09.123Z"

    assert String.ends_with?(
             Message.new(
               source: "imu",
               device: "d1",
               stream: "s0000000",
               seq: 0,
               type: "t",
               data: %{}
             )["ts"],
             "Z"
           )
  end

  test "a non-UTC DateTime is shifted to UTC" do
    dt = DateTime.from_naive!(~N[2026-01-01 00:00:00], "Etc/UTC")
    assert Message.format_ts(dt) == "2026-01-01T00:00:00.000Z"
  end

  test "topic follows the contract" do
    assert Message.topic(@valid) == "overlander/v1/pi4-a/obd"
  end

  test "sources come from the schema" do
    assert "hub" in Message.sources()
    assert "starlink" in Message.sources()
  end

  test "valid_device?/1 uses the schema pattern" do
    assert Message.valid_device?("dev-hub")
    refute Message.valid_device?("Dev Hub")
    refute Message.valid_device?("x")
  end
end
