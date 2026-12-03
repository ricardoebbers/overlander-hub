defmodule Hub.Restart do
  @moduledoc """
  Restarts one of the hub's own processes when the server asks: a source's
  runner, by the name it is supervised under (`Hub.Source.Runner.health_name/2`),
  or `"uplink"` (`Hub.Uplink`). The request comes as a `restart` push on the
  `readings` channel (`contracts/restart.schema.json`, ADR 0023);
  `Hub.Publisher.Channel` sends back the reply this module builds
  (`contracts/restart-reply.schema.json`).

  Its own supervisor stops it (`Supervisor.terminate_child/2`: neither the
  runner nor the uplink traps exits, so a stuck one stops at once) and starts
  it again (`Supervisor.restart_child/2`). Unlike a crash, this does not count
  towards the supervisor's restart limit, so restarts asked from the board
  can never take the other sources down with it. A runner then runs its
  source's `init/1` again, as at boot; the uplink re-sends from the lowest
  unacknowledged seq. Nothing here calls into a source or a driver, so a
  restart never sends anything to the car, the power station or the cameras
  (FD-01). The outbox is untouched.

  Only the names below can match. A name the hub does not supervise is
  `"unknown_source"`; a request that breaks the contract (or comes from a
  newer one) is `"refused"`. Neither does anything.
  """

  require Logger

  @contracts Path.expand("../../../contracts", __DIR__)
  @request_path Path.join(@contracts, "restart.schema.json")
  @reply_path Path.join(@contracts, "restart-reply.schema.json")
  @external_resource @request_path
  @external_resource @reply_path

  @request @request_path |> File.read!() |> Jason.decode!() |> JSV.build!(formats: true)
  @reply @reply_path |> File.read!() |> Jason.decode!() |> JSV.build!(formats: true)

  @doc """
  Handles one request. Returns `{:ok, reply}`, or `:error` when the request
  has no id a reply could carry back (it is logged and nothing is done).
  """
  @spec run(term()) :: {:ok, map()} | :error
  def run(request) do
    result =
      case validate_request(request) do
        :ok -> restart(request["target"])
        {:error, _} -> "refused"
      end

    reply = %{"v" => 1, "id" => id(request), "result" => result}

    case validate_reply(reply) do
      :ok ->
        {:ok, reply}

      {:error, _} ->
        Logger.warning("restart: request without a usable id, not answered: #{inspect(request)}")
        :error
    end
  end

  @doc "Checks a request against `contracts/restart.schema.json`."
  @spec validate_request(term()) :: :ok | {:error, map()}
  def validate_request(request), do: validate(request, @request)

  @doc "Checks a reply against `contracts/restart-reply.schema.json`."
  @spec validate_reply(term()) :: :ok | {:error, map()}
  def validate_reply(reply), do: validate(reply, @reply)

  defp validate(data, root) do
    case JSV.validate(data, root, cast: false) do
      {:ok, _} -> :ok
      {:error, err} -> {:error, JSV.normalize_error(err)}
    end
  end

  defp id(%{"id" => id}), do: id
  defp id(_request), do: nil

  defp restart(target) do
    {supervisor, id} = child(target)

    case Supervisor.terminate_child(supervisor, id) do
      :ok ->
        Logger.warning("restart: the server asked to restart #{target}")
        # Cannot fail: neither child's init/1 does work that can (a runner
        # opens its source on its first poll, after init/1).
        {:ok, _pid} = Supervisor.restart_child(supervisor, id)
        "ok"

      {:error, :not_found} ->
        unknown(target)
    end
  catch
    # No such supervisor (the hub is starting or shutting down).
    :exit, _reason -> unknown(target)
  end

  # "uplink" is the uplink, so no source may take that name.
  defp child("uplink"), do: {Hub.Pipeline, Hub.Uplink}
  defp child(name), do: {Hub.Source.Supervisor, {Hub.Source.Runner, name}}

  defp unknown(target) do
    Logger.warning("restart: the server asked for #{inspect(target)}, which the hub does not run")
    "unknown_source"
  end
end
