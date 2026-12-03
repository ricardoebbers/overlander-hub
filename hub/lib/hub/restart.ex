defmodule Hub.Restart do
  @moduledoc """
  Restarts one of the hub's own processes when the server asks: a source's
  runner, by the name it is supervised under (`Hub.Source.Runner.health_name/2`),
  or `"uplink"` (`Hub.Uplink`). The request comes as a `restart` push on the
  `readings` channel (`contracts/restart.schema.json`, ADR 0023);
  `Hub.Publisher.Channel` sends back the reply this module builds
  (`contracts/restart-reply.schema.json`).

  The process is killed and its own supervisor starts it again, exactly as
  after a crash: a runner runs its source's `init/1` again, the uplink
  re-sends from the lowest unacknowledged seq. Nothing here calls into a
  source or a driver, so a restart never sends anything to the car, the
  power station or the cameras (FD-01). The outbox is untouched.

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
    case whereis(target) do
      nil ->
        Logger.warning(
          "restart: the server asked for #{inspect(target)}, which the hub does not run"
        )

        "unknown_source"

      pid ->
        Logger.warning("restart: the server asked to restart #{target}")
        ref = Process.monitor(pid)
        # Killed, not stopped: a stuck process may not answer a shutdown.
        # Its supervisor restarts it like after any crash.
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> "ok"
        end
    end
  end

  defp whereis("uplink"), do: Process.whereis(Hub.Uplink)

  defp whereis(name) do
    Enum.find_value(Supervisor.which_children(Hub.Source.Supervisor), fn
      {{Hub.Source.Runner, ^name}, pid, _type, _modules} when is_pid(pid) -> pid
      _child -> nil
    end)
  catch
    # No source supervisor (the hub is starting or shutting down).
    :exit, _reason -> nil
  end
end
