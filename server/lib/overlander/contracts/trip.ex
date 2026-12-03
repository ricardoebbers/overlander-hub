defmodule Overlander.Contracts.Trip do
  @moduledoc """
  Checks a decoded trip export against `contracts/trip.schema.json`. Read and
  compiled while this module compiles, like `Overlander.Contracts.Message`.
  """

  @contract_path Path.expand("../../../../contracts/trip.schema.json", __DIR__)
  @external_resource @contract_path

  @raw_contract @contract_path |> File.read!() |> JSON.decode!()
  @compiled_root JSV.build!(@raw_contract, formats: true)
  @version hd(@raw_contract["properties"]["schema_version"]["enum"])

  @doc "The `schema_version` this server writes; the schema lists the older ones it still reads."
  @spec version() :: String.t()
  def version, do: @version

  @doc """
  Validates a decoded export. Returns the map untouched, or the problems found
  as "<JSON path>: <message>" lines.
  """
  @spec validate(term()) :: {:ok, map()} | {:error, [String.t()]}
  def validate(export) when is_map(export) do
    case JSV.validate(export, @compiled_root, cast: false) do
      {:ok, _} -> {:ok, export}
      {:error, failure} -> {:error, problems(JSV.normalize_error(failure))}
    end
  end

  def validate(_not_a_map), do: {:error, ["#: must be a JSON object"]}

  # Containers only repeat that something inside them failed; the leaves say what.
  defp problems(%{details: details}) do
    for unit <- details,
        %{kind: kind, message: message} <- unit.errors,
        kind not in [:properties, :items, :"$ref"],
        uniq: true do
      "#{unit.instanceLocation}: #{message}"
    end
  end
end
