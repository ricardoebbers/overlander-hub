defmodule Overlander.Contracts.Restart do
  @moduledoc """
  The restart request the server sends the hub (`contracts/restart.schema.json`)
  and the hub's reply (`contracts/restart-reply.schema.json`), ADR 0023. Both
  files are shared with the hub and compiled in here.
  """

  @contracts Path.expand("../../../../contracts", __DIR__)
  @request_path Path.join(@contracts, "restart.schema.json")
  @reply_path Path.join(@contracts, "restart-reply.schema.json")
  @external_resource @request_path
  @external_resource @reply_path

  @request @request_path |> File.read!() |> JSON.decode!() |> JSV.build!(formats: true)
  @reply @reply_path |> File.read!() |> JSON.decode!() |> JSV.build!(formats: true)

  @doc "A request to restart `target`, checked against the contract."
  @spec request(Ecto.UUID.t(), String.t()) :: {:ok, map()} | {:error, map()}
  def request(id, target) do
    request = %{"v" => 1, "id" => id, "target" => target}

    with :ok <- validate_request(request), do: {:ok, request}
  end

  @doc "Checks a request against `contracts/restart.schema.json`."
  @spec validate_request(term()) :: :ok | {:error, map()}
  def validate_request(request), do: validate(request, @request)

  @doc "Checks a hub's reply against `contracts/restart-reply.schema.json`."
  @spec validate_reply(term()) :: :ok | {:error, map()}
  def validate_reply(reply), do: validate(reply, @reply)

  defp validate(data, root) do
    case JSV.validate(data, root, cast: false) do
      {:ok, _} -> :ok
      {:error, failure} -> {:error, JSV.normalize_error(failure)}
    end
  end
end
