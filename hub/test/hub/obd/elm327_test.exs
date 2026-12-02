defmodule Hub.Obd.Elm327Test do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Hub.Obd.Elm327

  doctest Elm327

  describe "decode/1 examples" do
    test "speed with spaces and prompt" do
      assert Elm327.decode("41 0D 3C\r\r>") == {:ok, %{pid: "0D", value: 60, unit: "km/h"}}
    end

    test "rpm without spaces" do
      assert Elm327.decode("410C1AF8\r>") == {:ok, %{pid: "0C", value: 1726.0, unit: "rpm"}}
    end

    test "fuel level" do
      assert {:ok, %{pid: "2F", unit: "%", value: v}} = Elm327.decode("41 2F FF\r>")
      assert v == 100.0
    end

    test "control module voltage" do
      assert {:ok, %{pid: "42", unit: "V", value: v}} = Elm327.decode("41 42 36 B0\r>")
      assert_in_delta v, 14.0, 1.0e-9
    end

    test "hybrid battery remaining" do
      assert {:ok, %{pid: "5B", unit: "%", value: v}} = Elm327.decode("41 5B 80")
      assert_in_delta v, 100 * 128 / 255, 1.0e-9
    end

    test "lower-case, SEARCHING... first, LF line endings" do
      assert {:ok, %{pid: "0D", value: 12}} = Elm327.decode("SEARCHING...\n41 0d 0c\n\n>")
    end

    test "echoed command is skipped" do
      assert {:ok, %{pid: "0D", value: 255}} = Elm327.decode("010D\r41 0D FF\r\r>")
    end

    test "several ECUs answer: first decodable line wins" do
      assert {:ok, %{value: 1726.0}} = Elm327.decode("41 0C 1A F8\r41 0C 00 00\r>")
    end

    test "extra trailing bytes are ignored" do
      assert {:ok, %{value: 60}} = Elm327.decode("41 0D 3C 00\r>")
    end
  end

  describe "decode/1 errors" do
    test "NO DATA" do
      assert Elm327.decode("NO DATA\r\r>") == {:error, :no_data}
      assert Elm327.decode("SEARCHING...\rNO DATA\r>") == {:error, :no_data}
      assert Elm327.decode("010D\rNO DATA\r>") == {:error, :no_data}
    end

    test "adapter errors" do
      assert {:error, {:adapter_error, "UNABLETOCONNECT"}} = Elm327.decode("UNABLE TO CONNECT\r>")
      assert {:error, {:adapter_error, "CANERROR"}} = Elm327.decode("CAN ERROR\r>")
      assert {:error, {:adapter_error, "?"}} = Elm327.decode("?\r>")
      assert {:error, {:adapter_error, "STOPPED"}} = Elm327.decode("STOPPED\r>")
    end

    test "empty" do
      assert Elm327.decode("") == {:error, :empty}
      assert Elm327.decode("\r\r>") == {:error, :empty}
    end

    test "short, unsupported, wrong mode, malformed" do
      assert Elm327.decode("41 0C 1A\r>") == {:error, :short_response}
      assert Elm327.decode("41\r>") == {:error, :short_response}
      assert Elm327.decode("41 05 7B\r>") == {:error, {:unsupported_pid, "05"}}
      assert Elm327.decode("7F 01 12\r>") == {:error, {:unexpected_mode, "7F"}}
      assert Elm327.decode("41 0D 3\r>") == {:error, :malformed}
      assert Elm327.decode("hello") == {:error, :malformed}
      assert Elm327.decode(nil) == {:error, :malformed}
    end

    test "decode/2 checks the PID" do
      assert {:ok, %{pid: "0D"}} = Elm327.decode("0D", "41 0D 3C\r>")

      assert Elm327.decode("0C", "41 0D 3C\r>") ==
               {:error, {:pid_mismatch, expected: "0C", got: "0D"}}
    end
  end

  describe "properties" do
    property "encode -> decode round-trips through the PID formula" do
      check all(
              pid <- member_of(Elm327.supported_pids()),
              bytes <- list_of(integer(0..255), length: Elm327.data_bytes(pid)),
              spaces <- boolean()
            ) do
        response = Elm327.encode(pid, bytes, spaces: spaces)
        assert {:ok, %{pid: ^pid, value: value, unit: unit}} = Elm327.decode(response)
        assert unit == Elm327.unit(pid)
        assert_in_delta value, expected(pid, bytes), 1.0e-9
      end
    end

    property "values stay inside the PID's range" do
      check all(
              pid <- member_of(Elm327.supported_pids()),
              bytes <- list_of(integer(0..255), length: Elm327.data_bytes(pid))
            ) do
        {:ok, %{value: v}} = pid |> Elm327.encode(bytes) |> Elm327.decode()

        case pid do
          "0D" -> assert v in 0..255
          "0C" -> assert v >= 0 and v <= 16_383.75
          "42" -> assert v >= 0 and v <= 65.535
          _pct -> assert v >= 0 and v <= 100
        end
      end
    end

    property "arbitrary binaries never raise" do
      check all(input <- binary(), max_runs: 500) do
        assert match?({:ok, _}, Elm327.decode(input)) or match?({:error, _}, Elm327.decode(input))
      end
    end

    property "adapter-like garbage never raises" do
      alphabet = ~c"0123456789ABCDEFabcdef \r\n>.?NODATSERCHIG"

      check all(input <- string(alphabet, max_length: 40), max_runs: 500) do
        result = Elm327.decode(input)
        assert match?({:ok, %{pid: _, value: _, unit: _}}, result) or match?({:error, _}, result)
      end
    end
  end

  defp expected("0D", [a]), do: a
  defp expected("0C", [a, b]), do: (256 * a + b) / 4
  defp expected("2F", [a]), do: 100 * a / 255
  defp expected("42", [a, b]), do: (256 * a + b) / 1000
  defp expected("5B", [a]), do: 100 * a / 255
end
