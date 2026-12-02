defmodule Hub.Obd.Elm327 do
  @moduledoc """
  Pure decoder for ELM327 replies to OBD-II mode 01 requests.

  Accepts the raw text an adapter sends back, e.g. `"41 0D 3C\\r\\r>"`,
  with or without spaces, with a leading `SEARCHING...` line, an echoed
  command, or several ECU lines (the first decodable line wins).

  Supported PIDs:

  | PID | Meaning | Formula | Unit |
  | --- | --- | --- | --- |
  | `0D` | vehicle speed | `A` | km/h |
  | `0C` | engine speed | `(256A + B) / 4` | rpm |
  | `2F` | fuel tank level | `100A / 255` | % |
  | `42` | control module voltage | `(256A + B) / 1000` | V |
  | `5B` | hybrid/EV battery remaining | `100A / 255` | % |

  Never raises on any binary input.
  """

  @type obd_pid :: String.t()
  @type reading :: %{pid: obd_pid(), value: number(), unit: String.t()}
  @type error ::
          :empty
          | :no_data
          | :malformed
          | :short_response
          | {:adapter_error, String.t()}
          | {:unexpected_mode, String.t()}
          | {:unsupported_pid, obd_pid()}
          | {:pid_mismatch, expected: obd_pid(), got: obd_pid()}

  # pid => {data bytes needed, unit}
  @pids %{
    "0D" => {1, "km/h"},
    "0C" => {2, "rpm"},
    "2F" => {1, "%"},
    "42" => {2, "V"},
    "5B" => {1, "%"}
  }

  @adapter_errors ~w(UNABLE?TO?CONNECT CAN?ERROR BUS?INIT BUS?BUSY BUS?ERROR FB?ERROR DATA?ERROR
                     BUFFER?FULL STOPPED ERR ACT?ALERT LV?RESET)

  @doc "PIDs this decoder understands (two upper-case hex digits each)."
  @spec supported_pids() :: [obd_pid()]
  def supported_pids, do: @pids |> Map.keys() |> Enum.sort()

  @doc "The unit for a supported PID."
  @spec unit(obd_pid()) :: String.t()
  def unit(pid), do: @pids |> Map.fetch!(pid) |> elem(1)

  @doc "Number of data bytes a supported PID carries."
  @spec data_bytes(obd_pid()) :: pos_integer()
  def data_bytes(pid), do: @pids |> Map.fetch!(pid) |> elem(0)

  @doc """
  Decodes a reply and checks it answers `expected_pid`.
  """
  @spec decode(obd_pid(), term()) :: {:ok, reading()} | {:error, error()}
  def decode(expected_pid, response) do
    case decode(response) do
      {:ok, %{pid: ^expected_pid}} = ok -> ok
      {:ok, %{pid: got}} -> {:error, {:pid_mismatch, expected: expected_pid, got: got}}
      error -> error
    end
  end

  @doc """
  Decodes a reply.

      iex> Hub.Obd.Elm327.decode("41 0D 3C\\r\\r>")
      {:ok, %{pid: "0D", value: 60, unit: "km/h"}}

      iex> Hub.Obd.Elm327.decode("SEARCHING...\\r410C1AF8\\r>")
      {:ok, %{pid: "0C", value: 1726.0, unit: "rpm"}}

      iex> Hub.Obd.Elm327.decode("NO DATA\\r>")
      {:error, :no_data}
  """
  @spec decode(term()) :: {:ok, reading()} | {:error, error()}
  def decode(response) when is_binary(response) do
    response
    |> lines()
    |> Enum.reduce_while({:error, :empty}, fn line, best ->
      case decode_line(line) do
        {:ok, _} = ok -> {:halt, ok}
        {:error, _} = err -> {:cont, worse_of(best, err)}
      end
    end)
  end

  def decode(_), do: {:error, :malformed}

  @doc """
  Builds the reply an adapter would send for `pid` with the given data bytes
  (spaces, CR and prompt, as with the ELM327 defaults). Used by fakes and tests.

      iex> Hub.Obd.Elm327.encode("0D", [60])
      "41 0D 3C\\r\\r>"
  """
  @spec encode(obd_pid(), [byte()], keyword()) :: String.t()
  def encode(pid, bytes, opts \\ []) do
    sep = if Keyword.get(opts, :spaces, true), do: " ", else: ""

    hex =
      [0x41, String.to_integer(pid, 16) | bytes]
      |> Enum.map_join(sep, &(&1 |> Integer.to_string(16) |> String.pad_leading(2, "0")))

    hex <> "\r\r>"
  end

  @doc "Applies a PID's formula to its data bytes."
  @spec value(obd_pid(), [byte()]) :: number()
  def value("0D", [a | _]), do: a
  def value("0C", [a, b | _]), do: (256 * a + b) / 4
  def value("2F", [a | _]), do: 100 * a / 255
  def value("42", [a, b | _]), do: (256 * a + b) / 1000
  def value("5B", [a | _]), do: 100 * a / 255

  defp lines(response) do
    response
    |> String.split(["\r", "\n", ">"], trim: true)
    |> Enum.map(&normalize/1)
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "SEARCHING")))
  end

  # Byte-wise so that invalid UTF-8 can never raise.
  defp normalize(line) do
    for <<c <- line>>, c not in [?\s, ?\t, ?\v, ?\f], into: "" do
      if c in ?a..?z, do: <<c - 32>>, else: <<c>>
    end
  end

  defp decode_line("NODATA"), do: {:error, :no_data}
  defp decode_line("?"), do: {:error, {:adapter_error, "?"}}

  defp decode_line(line) do
    cond do
      adapter_error?(line) -> {:error, {:adapter_error, line}}
      line =~ ~r/\A([0-9A-F]{2})+\z/ -> line |> Base.decode16!() |> decode_bytes()
      true -> {:error, :malformed}
    end
  end

  defp adapter_error?(line) do
    Enum.any?(@adapter_errors, fn word ->
      String.starts_with?(line, String.replace(word, "?", ""))
    end)
  end

  defp decode_bytes(<<0x41, pid_byte, data::binary>>) do
    pid = pid_byte |> Integer.to_string(16) |> String.pad_leading(2, "0")

    case Map.fetch(@pids, pid) do
      {:ok, {needed, unit}} when byte_size(data) >= needed ->
        {:ok, %{pid: pid, value: value(pid, :binary.bin_to_list(data)), unit: unit}}

      {:ok, _} ->
        {:error, :short_response}

      :error ->
        {:error, {:unsupported_pid, pid}}
    end
  end

  defp decode_bytes(<<0x41>>), do: {:error, :short_response}

  defp decode_bytes(<<mode, _::binary>>),
    do: {:error, {:unexpected_mode, mode |> Integer.to_string(16) |> String.pad_leading(2, "0")}}

  # Keep the most specific error across lines: an echoed command line yields
  # :unexpected_mode, which should not hide a later NO DATA.
  @rank %{empty: 0, malformed: 1, unexpected_mode: 2}
  defp worse_of({:error, a} = best, {:error, b} = err) do
    if rank(b) >= rank(a), do: err, else: best
  end

  defp rank(reason) when is_tuple(reason), do: Map.get(@rank, elem(reason, 0), 3)
  defp rank(reason), do: Map.get(@rank, reason, 3)
end
