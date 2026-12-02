defmodule Overlander.Contracts.Message do
  @moduledoc """
  Checks a decoded telemetry envelope against `contracts/message.schema.json`.

  The schema file is shared with the hub; it is read and compiled while this
  module compiles, so editing the contract forces a recompile here.
  """

  @contract_path Path.expand("../../../../contracts/message.schema.json", __DIR__)
  @external_resource @contract_path

  @raw_contract @contract_path |> File.read!() |> JSON.decode!()
  @compiled_root JSV.build!(@raw_contract, formats: true)
  @source_names @raw_contract["properties"]["source"]["enum"]
  @version @raw_contract["properties"]["v"]["const"]

  @doc "The contract version (`v`) this server accepts."
  @spec version() :: pos_integer()
  def version, do: @version

  @doc "Every source id the contract accepts, in schema order."
  @spec sources() :: [String.t()]
  def sources, do: @source_names

  @doc """
  Validates a decoded envelope. Returns the map untouched on success, or a
  JSON-friendly error description on failure.
  """
  @spec validate(map()) :: {:ok, map()} | {:error, map()}
  def validate(envelope) when is_map(envelope) do
    case JSV.validate(envelope, @compiled_root, cast: false) do
      {:ok, _} -> {:ok, envelope}
      {:error, failure} -> {:error, JSV.normalize_error(failure)}
    end
  end

  def validate(_not_a_map), do: {:error, %{"message" => "envelope must be a JSON object"}}
end
