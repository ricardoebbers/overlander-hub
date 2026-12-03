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
  maps join the stops with straight lines, and the leg keeps the stops it
  failed for (`route_failed_key`, #205) so the editor says so and offers to
  ask again at once (`Overlander.Trips.retry_route/2`). The `routes` queue
  runs one job at a time.

  The same job with a `trip_id` finds the road between each two consecutive
  overnight places of the trip (#119, `Overlander.Trips.OvernightPlace`), in
  order, one request per stretch not yet known, under the same rules; a
  stretch stored before an outage stays stored. Roads are shared both ways:
  a leg through the same two points as a stretch reuses it, and the reverse.

  Each stored answer, and a leg's failure, is broadcast to the trip as
  `{:routed, leg_id}` or `{:routed, {:place, place_id}}` (`subscribe/1`), so
  an open trip editor shows it without a reload.
  """
  use Oban.Worker,
    queue: :routes,
    # A leg (or a trip's places) changed twice before its job ran needs one request.
    unique: [keys: [:leg_id, :trip_id], states: [:available], period: :infinity]

  import Ecto.Query

  alias Overlander.Repo
  alias Overlander.Trips.{Leg, OvernightPlace, RoadRoute}

  @pubsub Overlander.PubSub

  @doc "Subscribes the caller to `{:routed, _}` for the legs and places of trip `trip_id`."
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

  def perform(%Oban.Job{args: %{"trip_id" => trip_id}}) do
    from(p in OvernightPlace, where: p.trip_id == ^trip_id, order_by: p.position)
    |> Repo.all()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.reduce_while(:ok, fn [previous, place], :ok ->
      case route_place(place, previous) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # Known for these two places, as for a leg's stops.
  defp route_place(place, previous) do
    key = RoadRoute.key([previous, place])

    if place.route_key == key and (place.route == nil or place.route_metres != nil) do
      :ok
    else
      case known(key) || RoadRoute.route([previous, place]) do
        {:ok, road} -> store_place(place, road, key)
        {:error, :no_route} -> store_place(place, %{line: nil, metres: nil, seconds: nil}, key)
        {:error, :unavailable} = error -> error
      end
    end
  end

  # Only while the place is still where it was asked from: a place moved
  # meanwhile gets its own job, and `OvernightPlace.drive/2` checks the key.
  defp store_place(place, road, key) do
    from(p in OvernightPlace,
      where: p.id == ^place.id and p.lat == ^place.lat and p.lon == ^place.lon
    )
    |> Repo.update_all(
      set: [
        route: road.line,
        route_metres: road.metres,
        route_seconds: road.seconds,
        route_key: key
      ]
    )
    |> case do
      {0, _} ->
        :ok

      {1, _} ->
        Phoenix.PubSub.broadcast(
          @pubsub,
          topic(place.trip_id),
          {:routed, {:place, place.id}}
        )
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
      {:error, :unavailable} = error -> failed(leg, key, error)
    end
  end

  # Still an error, so Oban retries it; `Leg.drive/1` ignores a failure for
  # stops the leg no longer has.
  defp failed(leg, key, error) do
    from(l in Leg, where: l.id == ^leg.id)
    |> Repo.update_all(set: [route_failed_key: key])
    |> tell(leg)

    error
  end

  # A leg's or an overnight place's: the same points, the same road.
  defp known(key) do
    leg =
      from(l in Leg,
        where: l.route_key == ^key and (is_nil(l.route) or not is_nil(l.route_metres)),
        select: {l.route, l.route_metres, l.route_seconds},
        limit: 1
      )

    place =
      from(p in OvernightPlace,
        where: p.route_key == ^key and (is_nil(p.route) or not is_nil(p.route_metres)),
        select: {p.route, p.route_metres, p.route_seconds},
        limit: 1
      )

    (Repo.one(leg) || Repo.one(place))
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
    |> tell(leg)
  end

  # Removed while OSRM answered (with its trip, maybe): nothing to tell.
  defp tell({0, _}, _leg), do: :ok

  defp tell({1, _}, leg),
    do: Phoenix.PubSub.broadcast(@pubsub, topic(leg.day.trip_id), {:routed, leg.id})
end
