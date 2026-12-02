defmodule Overlander.Trips do
  @moduledoc """
  Trip admin (AD-01, AD-02, AD-03, AD-10, AD-11): trips, their days, the legs
  of each day and the stops of each leg. Only the owner reads or changes them
  here; readers will get their own filtered view.

  Days, legs and stops keep a 1-based `position` among their siblings. Adding
  appends; moving and deleting renumber the siblings in one transaction (the
  uniqueness check is deferred to commit).
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Overlander.Accounts.Scope
  alias Overlander.Repo
  alias Overlander.Trips.{Day, Leg, Stop, Trip}

  @type item :: Day.t() | Leg.t() | Stop.t()

  # ── Trips ──────────────────────────────────────────────────────────────

  @doc "All trips, newest first (owner only)."
  @spec list_trips(Scope.t()) :: [Trip.t()]
  def list_trips(%Scope{} = scope) do
    if Scope.owner?(scope),
      do: Repo.all(from t in Trip, order_by: [desc: t.inserted_at, desc: t.id]),
      else: []
  end

  @doc "A trip with its days, legs and stops in order, or nil."
  @spec get_trip(Scope.t(), integer() | String.t()) :: Trip.t() | nil
  def get_trip(%Scope{} = scope, id) do
    if Scope.owner?(scope) do
      Trip |> Repo.get(id) |> Repo.preload(days: [legs: :stops])
    end
  end

  @doc "Changeset for the trip form."
  def change_trip(%Trip{} = trip, attrs \\ %{}), do: Trip.changeset(trip, attrs)

  @spec create_trip(Scope.t(), map()) :: {:ok, Trip.t()} | {:error, term()}
  def create_trip(%Scope{} = scope, attrs) do
    with :ok <- require_owner(scope) do
      %Trip{} |> Trip.changeset(attrs) |> Repo.insert()
    end
  end

  @doc """
  Updates name, departure or time zone. Day dates follow the departure
  automatically because they are derived, never stored (AD-10).
  """
  @spec update_trip(Scope.t(), Trip.t(), map()) :: {:ok, Trip.t()} | {:error, term()}
  def update_trip(%Scope{} = scope, %Trip{} = trip, attrs) do
    with :ok <- require_owner(scope) do
      trip |> Trip.changeset(attrs) |> Repo.update()
    end
  end

  # ── State (AD-11) ──────────────────────────────────────────────────────

  @doc "\"Iniciar viagem\": planned → in progress."
  @spec start_trip(Scope.t(), Trip.t(), DateTime.t()) :: {:ok, Trip.t()} | {:error, term()}
  def start_trip(%Scope{} = scope, %Trip{} = trip, now \\ DateTime.utc_now()) do
    with :ok <- require_owner(scope) do
      transition(trip, "planned", "in_progress", now)
    end
  end

  @doc "\"Encerrar viagem\": in progress → finished."
  @spec finish_trip(Scope.t(), Trip.t(), DateTime.t()) :: {:ok, Trip.t()} | {:error, term()}
  def finish_trip(%Scope{} = scope, %Trip{} = trip, now \\ DateTime.utc_now()) do
    with :ok <- require_owner(scope) do
      transition(trip, "in_progress", "finished", now)
    end
  end

  @doc """
  Moves every planned trip whose departure instant has passed to in progress.
  Called by `Overlander.Trips.Autostart` every minute. Returns the trips it started.
  """
  @spec start_due_trips(DateTime.t()) :: [Trip.t()]
  def start_due_trips(now \\ DateTime.utc_now()) do
    from(t in Trip, where: t.state == "planned" and not is_nil(t.departure_date))
    |> Repo.all()
    |> Enum.filter(fn trip ->
      departs = Trip.departs_at(trip)
      departs && DateTime.compare(departs, now) != :gt
    end)
    |> Enum.flat_map(fn trip ->
      case transition(trip, "planned", "in_progress", now) do
        {:ok, started} -> [started]
        {:error, _} -> []
      end
    end)
  end

  @doc """
  Whether the day plan has the car on the road or parked at `now` (AL-04): on
  the road on a day, of a trip in progress, that has at least one leg; parked
  on any other day (no trip in progress, a rest day without legs, outside the
  planned days). Dates follow the trip's time zone, like the day headings.
  """
  # shortcut: a day with legs counts as road all day, nights included; revisit when the day plan has driving hours (#74)
  @spec mode_at(DateTime.t()) :: :road | :parked
  def mode_at(now \\ DateTime.utc_now()) do
    from(t in Trip,
      join: d in assoc(t, :days),
      join: l in assoc(d, :legs),
      where: t.state == "in_progress" and not is_nil(t.departure_date),
      distinct: true,
      select: {t, d.position}
    )
    |> Repo.all()
    |> Enum.any?(fn {trip, position} ->
      Trip.day_date(trip, position) ==
        now |> DateTime.shift_zone!(trip.time_zone) |> DateTime.to_date()
    end)
    |> if(do: :road, else: :parked)
  end

  # Conditional update so a button press and the autostart tick cannot both win.
  defp transition(%Trip{id: id}, from, to, now) do
    stamp = if to == "in_progress", do: :started_at, else: :finished_at
    at = DateTime.truncate(now, :second)

    {count, rows} =
      from(t in Trip, where: t.id == ^id and t.state == ^from, select: t)
      |> Repo.update_all(set: [{:state, to}, {stamp, at}, {:updated_at, at}])

    case {count, rows} do
      {1, [trip]} -> {:ok, trip}
      _ -> {:error, :invalid_state}
    end
  end

  # ── Days, legs, stops ──────────────────────────────────────────────────

  @doc "Appends a day to the trip."
  @spec add_day(Scope.t(), Trip.t(), map()) :: {:ok, Day.t()} | {:error, term()}
  def add_day(%Scope{} = scope, %Trip{id: trip_id}, attrs \\ %{}) do
    with :ok <- require_owner(scope) do
      insert_last(%Day{trip_id: trip_id}, Day.changeset(%Day{}, attrs), :trip_id, trip_id)
    end
  end

  @doc "Appends a leg to a day."
  @spec add_leg(Scope.t(), Day.t(), map()) :: {:ok, Leg.t()} | {:error, term()}
  def add_leg(%Scope{} = scope, %Day{id: day_id}, attrs) do
    with :ok <- require_owner(scope) do
      insert_last(%Leg{day_id: day_id}, Leg.changeset(%Leg{}, attrs), :day_id, day_id)
    end
  end

  @doc "Appends a stop to a leg."
  @spec add_stop(Scope.t(), Leg.t(), map()) :: {:ok, Stop.t()} | {:error, term()}
  def add_stop(%Scope{} = scope, %Leg{id: leg_id}, attrs) do
    with :ok <- require_owner(scope) do
      insert_last(%Stop{leg_id: leg_id}, Stop.changeset(%Stop{}, attrs), :leg_id, leg_id)
    end
  end

  @doc "Changeset for a day, leg or stop form."
  def change_day(%Day{} = day, attrs \\ %{}), do: Day.changeset(day, attrs)
  def change_leg(%Leg{} = leg, attrs \\ %{}), do: Leg.changeset(leg, attrs)

  def change_stop(%Stop{} = stop, attrs \\ %{}),
    do: Stop.changeset(%{stop | coordinates: Stop.coordinates_text(stop)}, attrs)

  @doc "Edits a day, leg or stop."
  @spec update_item(Scope.t(), item(), map()) :: {:ok, item()} | {:error, term()}
  def update_item(%Scope{} = scope, item, attrs) do
    with :ok <- require_owner(scope) do
      item |> changeset_for(attrs) |> Repo.update()
    end
  end

  @doc "Deletes a day, leg or stop (and what it holds) and closes the gap."
  @spec delete_item(Scope.t(), item()) :: {:ok, item()} | {:error, term()}
  def delete_item(%Scope{} = scope, item) do
    with :ok <- require_owner(scope) do
      {parent_field, parent_id} = parent_of(item)

      Multi.new()
      |> Multi.delete(:deleted, item)
      |> Multi.run(:renumber, fn repo, _ ->
        renumber(repo, item.__struct__, parent_field, parent_id, & &1)
      end)
      |> Repo.transact()
      |> case do
        {:ok, %{deleted: deleted}} -> {:ok, deleted}
        {:error, _step, reason, _} -> {:error, reason}
      end
    end
  end

  @doc """
  Moves a day, leg or stop to `new_position` among its siblings (1-based,
  clamped to the valid range) and renumbers the rest.
  """
  @spec move_item(Scope.t(), item(), integer()) :: :ok | {:error, term()}
  def move_item(%Scope{} = scope, item, new_position) when is_integer(new_position) do
    with :ok <- require_owner(scope) do
      {parent_field, parent_id} = parent_of(item)

      Repo.transact(fn repo ->
        renumber(
          repo,
          item.__struct__,
          parent_field,
          parent_id,
          &place(&1, item.id, new_position)
        )
      end)
      |> case do
        {:ok, _} -> :ok
        error -> error
      end
    end
  end

  @doc "A day, leg or stop of a trip by id, or nil when it belongs elsewhere."
  @spec get_item(Trip.t(), :day | :leg | :stop, integer() | String.t()) :: item() | nil
  def get_item(%Trip{id: trip_id}, :day, id),
    do: Repo.one(from d in Day, where: d.id == ^id and d.trip_id == ^trip_id)

  def get_item(%Trip{id: trip_id}, :leg, id),
    do:
      Repo.one(
        from l in Leg,
          join: d in assoc(l, :day),
          where: l.id == ^id and d.trip_id == ^trip_id
      )

  def get_item(%Trip{id: trip_id}, :stop, id),
    do:
      Repo.one(
        from s in Stop,
          join: l in assoc(s, :leg),
          join: d in assoc(l, :day),
          where: s.id == ^id and d.trip_id == ^trip_id
      )

  # ── Helpers ────────────────────────────────────────────────────────────

  defp insert_last(struct, changeset, parent_field, parent_id) do
    Repo.transact(fn repo ->
      # Lock the parent row: with no siblings yet there is nothing else to lock,
      # and two appends must not both pick position 1.
      from(p in parent_schema(parent_field), where: p.id == ^parent_id, lock: "FOR UPDATE")
      |> repo.one()

      last =
        from(i in struct.__struct__,
          where: field(i, ^parent_field) == ^parent_id,
          select: max(i.position)
        )
        |> repo.one()
        |> Kernel.||(0)

      changeset
      |> Ecto.Changeset.change(Map.take(struct, [parent_field]))
      |> Ecto.Changeset.put_change(:position, last + 1)
      |> repo.insert()
    end)
  end

  defp renumber(repo, schema, parent_field, parent_id, reorder) do
    ids =
      from(i in schema,
        where: field(i, ^parent_field) == ^parent_id,
        order_by: [asc: i.position, asc: i.id],
        select: i.id,
        lock: "FOR UPDATE"
      )
      |> repo.all()
      |> reorder.()

    ids
    |> Enum.with_index(1)
    |> Enum.each(fn {id, position} ->
      from(i in schema, where: i.id == ^id) |> repo.update_all(set: [position: position])
    end)

    {:ok, length(ids)}
  end

  defp place(ids, id, position) do
    ids |> List.delete(id) |> List.insert_at(clamp(position, length(ids)) - 1, id)
  end

  defp parent_schema(:trip_id), do: Trip
  defp parent_schema(:day_id), do: Day
  defp parent_schema(:leg_id), do: Leg

  defp parent_of(%Day{trip_id: id}), do: {:trip_id, id}
  defp parent_of(%Leg{day_id: id}), do: {:day_id, id}
  defp parent_of(%Stop{leg_id: id}), do: {:leg_id, id}

  defp changeset_for(%Day{} = day, attrs), do: Day.changeset(day, attrs)
  defp changeset_for(%Leg{} = leg, attrs), do: Leg.changeset(leg, attrs)
  defp changeset_for(%Stop{} = stop, attrs), do: change_stop(stop, attrs)

  defp clamp(_position, 0), do: 1
  defp clamp(position, count), do: position |> max(1) |> min(count)

  defp require_owner(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})
end
