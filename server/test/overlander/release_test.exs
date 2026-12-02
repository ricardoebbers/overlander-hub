defmodule Overlander.ReleaseTest do
  use Overlander.DataCase, async: true

  import ExUnit.CaptureIO

  alias Overlander.Release
  alias Overlander.Telemetry.IngestTokens

  describe "replace_ingest_token/1" do
    test "prints only the new raw token, which works, and revokes the device's old one" do
      {:ok, old_raw, _old} = IngestTokens.create("Old card", "pi4-a")

      output = capture_io(fn -> Release.replace_ingest_token("pi4-a") end)

      # Provisioning reads stdout as the token, so nothing else may be printed.
      assert [raw] = String.split(output, "\n", trim: true)
      assert {:ok, %{device: "pi4-a"}} = IngestTokens.verify(raw)
      assert :error = IngestTokens.verify(old_raw)
    end

    test "raises on a device id outside the contract and prints nothing" do
      assert capture_io(fn ->
               assert_raise ArgumentError, fn -> Release.replace_ingest_token("Not A Device") end
             end) == ""
    end
  end
end
