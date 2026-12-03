defmodule Overlander.Trips.RouteLeg do
  @moduledoc """
  Oban job that finds the road between a leg's stops (#145), with its
  distance and driving time (#112), and stores them on the leg, so pages never
  wait on OSRM. `Overlander.Trips` enqueues it
  whenever a leg's stops change (added, edited, moved, deleted, imported).

  Nothing is asked when the leg has fewer than two stops, or when the route
  for its stops is already known, on this leg or another (a trip imported
  again). OSRM's answer that there is no road (a stop out at sea) is kept as
  known too. An outage, a refusal or a reply that fails the checks is
  retried with Oban's backoff, 20 attempts over about two weeks; until then
  maps join the stops with straight lines. The `routes` queue runs one job at
  a time.

  Each stored answer is broadcast to the leg's trip as `{:routed, leg_id}`
  (`subscribe/1`), so an open trip editor shows it without a reload.
  """
  use Oban.Worker,
    queue: :routes,
    # A leg changed twice before its job ran needs one request.
    unique: [keys: [:leg_id], states: [:available], period: :infinity]

  import Ecto.Query

  alias Overlander.Repo
  alias Overlander.Trips.{Leg, RoadRoute}

  @pubsub Overlander.PubSub

  @doc "Subscribes the caller to `{:routed, leg_id}` for the legs of trip `trip_id`."
  @spec subscribe(integer()) :: :ok | {:error, term()}
  def subscribe(trip_id), do: Phoenix.PubSub.subscribe(@pubsub, topic(trip_id))

  defp topic(trip_id), do: "trip_routes:#{trip_id}"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"leg_id" => id}}) do
    case Leg |> Repo.get(id) |> Repo.preload([:stops, :day]) do
      # The leg was removed.
      nil -> :ok
      leg -> route(leg, RoadRoute.key(leg.stops))
    end
  end

  defp route(_leg, nil), do: :ok

  # Known for these stops, unless only the road is: one stored before its
  # distance and time were (#112) is asked for again.
  defp route(%Leg{route_key: key} = leg, key)
       when is_nil(leg.route) or not is_nil(leg.route_metres),
       do: :ok

  defp route(leg, key) do
    case known(key) || RoadRoute.route(leg.stops) do
      {:ok, road} -> store(leg, road, key)
      {:error, :no_route} -> store(leg, %{line: nil, metres: nil, seconds: nil}, key)
      {:error, :unavailable} = error -> error
    end
  end

  defp known(key) do
    from(l in Leg,
      where: l.route_key == ^key and (is_nil(l.route) or not is_nil(l.route_metres)),
      select: {l.route, l.route_metres, l.route_seconds},
      limit: 1
    )
    |> Repo.one()
    |> case do
      nil -> nil
      {nil, _, _} -> {:error, :no_route}
      {line, metres, seconds} -> {:ok, %{line: line, metres: metres, seconds: seconds}}
    end
  end

  # Stops changed while OSRM answered get their own job; `Leg.road/1` ignores
  # a route stored for stops the leg no longer has.
  defp store(leg, road, key) do
    from(l in Leg, where: l.id == ^leg.id)
    |> Repo.update_all(
      set: [
        route: road.line,
        route_metres: road.metres,
        route_seconds: road.seconds,
        route_key: key
      ]
    )
    |> case do
      # Removed while OSRM answered (with its trip, maybe): nothing to tell.
      {0, _} -> :ok
      {1, _} -> Phoenix.PubSub.broadcast(@pubsub, topic(leg.day.trip_id), {:routed, leg.id})
    end
  end
end
