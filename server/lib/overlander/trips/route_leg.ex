defmodule Overlander.Trips.RouteLeg do
  @moduledoc """
  Oban job that finds the road between a leg's stops (#145) and stores it on
  the leg, so pages never wait on OSRM. `Overlander.Trips` enqueues it
  whenever a leg's stops change (added, edited, moved, deleted, imported).

  Nothing is asked when the leg has fewer than two stops, or when the route
  for its stops is already known, on this leg or another (a trip imported
  again). OSRM's answer that there is no road (a stop out at sea) is kept as
  known too. An outage, a refusal or a reply that fails the checks is
  retried with Oban's backoff, 20 attempts over about two weeks; until then
  maps join the stops with straight lines. The `routes` queue runs one job at
  a time.
  """
  use Oban.Worker,
    queue: :routes,
    # A leg changed twice before its job ran needs one request.
    unique: [keys: [:leg_id], states: [:available], period: :infinity]

  import Ecto.Query

  alias Overlander.Repo
  alias Overlander.Trips.{Leg, RoadRoute}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"leg_id" => id}}) do
    case Leg |> Repo.get(id) |> Repo.preload(:stops) do
      # The leg was removed.
      nil -> :ok
      leg -> route(leg, RoadRoute.key(leg.stops))
    end
  end

  defp route(_leg, nil), do: :ok
  defp route(%Leg{route_key: key}, key), do: :ok

  defp route(leg, key) do
    case known(key) || RoadRoute.route(leg.stops) do
      {:ok, line} -> store(leg, line, key)
      {:error, :no_route} -> store(leg, nil, key)
      {:error, :unavailable} = error -> error
    end
  end

  defp known(key) do
    case Repo.one(from l in Leg, where: l.route_key == ^key, select: {l.route}, limit: 1) do
      nil -> nil
      {nil} -> {:error, :no_route}
      {line} -> {:ok, line}
    end
  end

  # Stops changed while OSRM answered get their own job; `Leg.road/1` ignores
  # a route stored for stops the leg no longer has.
  defp store(leg, line, key) do
    from(l in Leg, where: l.id == ^leg.id) |> Repo.update_all(set: [route: line, route_key: key])
    :ok
  end
end
