defmodule Overlander.Trips do
  @moduledoc """
  Trip admin (AD-01, AD-02, AD-03, AD-07, AD-08, AD-10, AD-11): trips, their
  days (border days, the stay that starts on each), the legs of each day and
  the stops of each leg, the trip's contacts, and the whole trip as a JSON
  file. Only the owner reads or changes them here; readers will get their own
  filtered view.

  Days, legs and stops keep a 1-based `position` among their siblings. Adding
  appends; moving and deleting renumber the siblings in one transaction (the
  uniqueness check is deferred to commit).
  """

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Query

  alias Ecto.Multi
  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Trip, as: TripContract
  alias Overlander.Repo
  alias Overlander.Trips.{Contact, Day, Leg, Lodging, Stop, Trip}

  @type item :: Day.t() | Leg.t() | Stop.t() | Lodging.t() | Contact.t()

  # ── Trips ──────────────────────────────────────────────────────────────

  @doc "All trips, newest first (owner only)."
  @spec list_trips(Scope.t()) :: [Trip.t()]
  def list_trips(%Scope{} = scope) do
    if Scope.owner?(scope),
      do: Repo.all(from t in Trip, order_by: [desc: t.inserted_at, desc: t.id]),
      else: []
  end

  @doc "A trip with its contacts, days (with their lodging), legs and stops in order, or nil."
  @spec get_trip(Scope.t(), integer() | String.t()) :: Trip.t() | nil
  def get_trip(%Scope{} = scope, id) do
    if Scope.owner?(scope) do
      Trip |> Repo.get(id) |> Repo.preload([:contacts, days: [:lodging, legs: :stops]])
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
  Moves every planned trip whose departure instant has passed to in progress,
  unless the departure had already passed when the trip was created (an
  imported trip, for one): that trip waits for "Iniciar viagem". Called by
  `Overlander.Trips.Autostart` every minute. Returns the trips it started.
  """
  @spec start_due_trips(DateTime.t()) :: [Trip.t()]
  def start_due_trips(now \\ DateTime.utc_now()) do
    from(t in Trip, where: t.state == "planned" and not is_nil(t.departure_date))
    |> Repo.all()
    |> Enum.filter(fn trip ->
      departs = Trip.departs_at(trip)

      departs && DateTime.compare(departs, now) != :gt &&
        DateTime.compare(departs, trip.inserted_at) == :gt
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
  the road on a day, of a trip in progress, that has at least one leg, within
  its driving hours (all day when it has none); parked at any other time (no
  trip in progress, a rest day without legs, outside the planned days, before
  the day's driving starts or after it ends). Dates and hours follow the
  trip's time zone, like the day headings, as wall-clock times.
  """
  @spec mode_at(DateTime.t()) :: :road | :parked
  def mode_at(now \\ DateTime.utc_now()) do
    from(t in Trip,
      join: d in assoc(t, :days),
      join: l in assoc(d, :legs),
      where: t.state == "in_progress" and not is_nil(t.departure_date),
      distinct: true,
      select: {t, d}
    )
    |> Repo.all()
    |> Enum.any?(fn {trip, day} ->
      local = DateTime.shift_zone!(now, trip.time_zone)

      Trip.day_date(trip, day.position) == DateTime.to_date(local) and
        driving_hours?(day, DateTime.to_time(local))
    end)
    |> if(do: :road, else: :parked)
  end

  defp driving_hours?(%Day{drive_start: start, drive_end: finish}, time) do
    (start == nil or Time.compare(time, start) != :lt) and
      (finish == nil or Time.compare(time, finish) == :lt)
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

  @doc "Starts a stay on a day. Refused when it shares a night with another stay of the trip."
  @spec add_lodging(Scope.t(), Day.t(), map()) :: {:ok, Lodging.t()} | {:error, term()}
  def add_lodging(%Scope{} = scope, %Day{} = day, attrs) do
    with :ok <- require_owner(scope) do
      %Lodging{day_id: day.id}
      |> Lodging.changeset(attrs)
      |> Ecto.Changeset.unique_constraint(:day_id)
      |> check_stay(day)
      |> Repo.insert()
    end
  end

  @doc "Adds a contact to the trip."
  @spec add_contact(Scope.t(), Trip.t(), map()) :: {:ok, Contact.t()} | {:error, term()}
  def add_contact(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope) do
      %Contact{trip_id: trip_id} |> Contact.changeset(attrs) |> Repo.insert()
    end
  end

  @doc """
  Day id → start day of an earlier stay it shares a night with. Saving refuses
  overlaps, but moving or removing days afterwards can still create one, so
  the editor shows them.
  """
  @spec overlapping_stays(Trip.t()) :: %{integer() => pos_integer()}
  def overlapping_stays(%Trip{days: days}) do
    days
    |> Enum.flat_map(fn
      %Day{lodging: %Lodging{nights: nights}} = day -> [{day.id, day.position, nights}]
      _ -> []
    end)
    |> earlier_overlaps()
    |> Map.new()
  end

  @doc "Changeset for a day, leg, stop, lodging or contact form."
  def change_day(%Day{} = day, attrs \\ %{}), do: Day.changeset(day, attrs)
  def change_leg(%Leg{} = leg, attrs \\ %{}), do: Leg.changeset(leg, attrs)

  def change_stop(%Stop{} = stop, attrs \\ %{}),
    do: Stop.changeset(%{stop | coordinates: Stop.coordinates_text(stop)}, attrs)

  def change_lodging(%Lodging{} = lodging, attrs \\ %{}),
    do: Lodging.changeset(%{lodging | coordinates: Stop.coordinates_text(lodging)}, attrs)

  def change_contact(%Contact{} = contact, attrs \\ %{}), do: Contact.changeset(contact, attrs)

  @doc "Edits a day, leg, stop, lodging or contact."
  @spec update_item(Scope.t(), item(), map()) :: {:ok, item()} | {:error, term()}
  def update_item(%Scope{} = scope, %Lodging{} = lodging, attrs) do
    with :ok <- require_owner(scope) do
      lodging
      |> change_lodging(attrs)
      |> check_stay(Repo.get!(Day, lodging.day_id))
      |> Repo.update()
    end
  end

  def update_item(%Scope{} = scope, item, attrs) do
    with :ok <- require_owner(scope) do
      item |> changeset_for(attrs) |> Repo.update()
    end
  end

  @doc "Deletes a day, leg or stop (and what it holds) and closes the gap; or a lodging or contact."
  @spec delete_item(Scope.t(), item()) :: {:ok, item()} | {:error, term()}
  def delete_item(%Scope{} = scope, %schema{} = item) when schema in [Lodging, Contact] do
    with :ok <- require_owner(scope), do: Repo.delete(item)
  end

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

  @doc "A day, leg, stop, lodging or contact of a trip by id, or nil when it belongs elsewhere."
  @spec get_item(Trip.t(), :day | :leg | :stop | :lodging | :contact, integer() | String.t()) ::
          item() | nil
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

  def get_item(%Trip{id: trip_id}, :lodging, id),
    do:
      Repo.one(
        from l in Lodging,
          join: d in assoc(l, :day),
          where: l.id == ^id and d.trip_id == ^trip_id
      )

  def get_item(%Trip{id: trip_id}, :contact, id),
    do: Repo.one(from c in Contact, where: c.id == ^id and c.trip_id == ^trip_id)

  # ── Stays ──────────────────────────────────────────────────────────────

  defp check_stay(changeset, %Day{id: day_id, trip_id: trip_id, position: position}) do
    case Ecto.Changeset.get_field(changeset, :nights) do
      nights when is_integer(nights) and nights > 0 ->
        add_overlap_error(changeset, {position, nights}, day_id, trip_id)

      _ ->
        changeset
    end
  end

  defp add_overlap_error(changeset, stay, day_id, trip_id) do
    others =
      from(l in Lodging,
        join: d in assoc(l, :day),
        where: d.trip_id == ^trip_id and d.id != ^day_id,
        order_by: d.position,
        select: {d.position, l.nights}
      )
      |> Repo.all()

    case overlap(stay, others) do
      nil ->
        changeset

      day ->
        Ecto.Changeset.add_error(
          changeset,
          :nights,
          dgettext_noop("errors", "overlaps the stay that starts on day %{day}"),
          day: day
        )
    end
  end

  # {key, start day, nights} → {key, start day of an earlier stay sharing a night}.
  defp earlier_overlaps(stays) do
    Enum.flat_map(stays, fn {key, position, nights} ->
      earlier = for {_, p, n} <- stays, p < position, do: {p, n}

      case overlap({position, nights}, earlier) do
        nil -> []
        day -> [{key, day}]
      end
    end)
  end

  # Checking out on the day another stay checks in is fine: no night is shared.
  defp overlap({position, nights}, others) do
    Enum.find_value(others, fn {other, other_nights} ->
      if other < position + nights and position < other + other_nights, do: other
    end)
  end

  # ── Export and import (AD-07) ──────────────────────────────────────────

  @doc """
  The whole trip in the `contracts/trip.schema.json` format, ready to encode.
  Takes a trip from `get_trip/2`, which already checked the owner.
  """
  @spec export_trip(Trip.t()) :: map()
  def export_trip(%Trip{} = trip) do
    %{
      "schema_version" => TripContract.version(),
      "trip" => %{
        "name" => trip.name,
        "departure_date" => trip.departure_date && Date.to_iso8601(trip.departure_date),
        "departure_time" => trip.departure_time && Time.to_iso8601(trip.departure_time),
        "time_zone" => trip.time_zone,
        "state" => trip.state,
        "started_at" => trip.started_at && DateTime.to_iso8601(trip.started_at),
        "finished_at" => trip.finished_at && DateTime.to_iso8601(trip.finished_at),
        "days" =>
          for day <- trip.days do
            compact(%{
              "index" => day.position,
              "title" => day.title,
              "notes" => day.notes,
              "is_border_day" => day.is_border_day,
              "drive_start" => time_text(day.drive_start),
              "drive_end" => time_text(day.drive_end),
              "lodging" => export_lodging(day.lodging),
              "legs" =>
                for leg <- day.legs do
                  compact(%{
                    "name" => leg.name,
                    "notes" => leg.notes,
                    "stops" =>
                      for stop <- leg.stops do
                        compact(%{
                          "name" => stop.name,
                          "kind" => stop.kind,
                          "location" => %{"lat" => stop.lat, "lon" => stop.lon},
                          "notes" => stop.notes
                        })
                      end
                  })
                end
            })
          end,
        "contacts" =>
          for contact <- trip.contacts do
            compact(%{
              "name" => contact.name,
              "category" => contact.category,
              "country" => contact.country,
              "city" => contact.city,
              "phone" => contact.phone,
              "notes" => contact.notes
            })
          end
      }
    }
  end

  defp time_text(nil), do: nil
  defp time_text(%Time{} = time), do: Time.to_iso8601(time)

  defp export_lodging(nil), do: nil

  defp export_lodging(%Lodging{} = lodging) do
    compact(%{
      "name" => lodging.name,
      "location" => %{"lat" => lodging.lat, "lon" => lodging.lon},
      "nights" => lodging.nights,
      "check_in" => lodging.check_in && Time.to_iso8601(lodging.check_in),
      "check_out" => lodging.check_out && Time.to_iso8601(lodging.check_out),
      "address" => lodging.address,
      "phone" => lodging.phone,
      "booking_url" => lodging.booking_url,
      "pet_policy" => lodging.pet_policy,
      "parking" => lodging.parking
    })
  end

  # Sections the schema plans but no screen stores yet (#9, #24, #29). Importing
  # them would drop them without a word, so a file that fills them is refused.
  @not_stored_yet ~w(documents requirements checklist_templates alert_params)

  @doc """
  Creates a new trip from a decoded export, all or nothing. The trip comes in
  planned whatever state the file has, so it never becomes a second trip in
  progress. Returns the trip, or the problems found ("<JSON path>: <message>")
  with nothing stored.
  """
  @spec import_trip(Scope.t(), term()) ::
          {:ok, Trip.t()} | {:error, :forbidden} | {:error, [String.t()]}
  def import_trip(%Scope{} = scope, export) do
    with :ok <- require_owner(scope),
         {:ok, %{"trip" => data}} <- TripContract.validate(export),
         :ok <- check_stored(data),
         :ok <- check_day_numbers(data["days"]),
         :ok <- check_stays(data["days"]) do
      case data |> trip_changeset() |> Repo.insert() do
        {:ok, trip} -> {:ok, get_trip(scope, trip.id)}
        {:error, changeset} -> {:error, changeset_problems(changeset)}
      end
    end
  end

  defp check_stored(data) do
    case for(key <- @not_stored_yet, data[key] not in [nil, [], %{}], do: "#/trip/#{key}") do
      [] -> :ok
      paths -> {:error, Enum.map(paths, &"#{&1}: this server does not store it yet")}
    end
  end

  defp check_day_numbers(days) do
    misnumbered =
      for {%{"index" => index}, i} <- Enum.with_index(days), index != i + 1 do
        "#/trip/days/#{i}/index: expected #{i + 1}, days are numbered 1, 2, 3... in order"
      end

    if misnumbered == [], do: :ok, else: {:error, misnumbered}
  end

  defp check_stays(days) do
    overlaps =
      days
      |> Enum.with_index()
      |> Enum.flat_map(fn
        {%{"lodging" => %{} = lodging}, i} -> [{i, i + 1, Map.get(lodging, "nights", 1)}]
        _ -> []
      end)
      |> earlier_overlaps()

    case overlaps do
      [] ->
        :ok

      _ ->
        {:error,
         for {i, day} <- overlaps do
           "#/trip/days/#{i}/lodging/nights: overlaps the stay that starts on day #{day}"
         end}
    end
  end

  # One nested changeset, so Repo.insert/1 stores the whole tree in one
  # transaction and any invalid field leaves nothing behind.
  defp trip_changeset(data) do
    %Trip{}
    |> Trip.changeset(Map.take(data, ~w(name departure_date departure_time time_zone)))
    |> Ecto.Changeset.put_assoc(:days, positioned(data["days"], &day_changeset/1))
    |> Ecto.Changeset.put_assoc(
      :contacts,
      Enum.map(data["contacts"] || [], &Contact.changeset(%Contact{}, &1))
    )
  end

  defp day_changeset(day) do
    %Day{}
    |> Day.changeset(day)
    |> Ecto.Changeset.put_assoc(:legs, positioned(day["legs"], &leg_changeset/1))
    |> Ecto.Changeset.put_assoc(:lodging, day["lodging"] && lodging_changeset(day["lodging"]))
  end

  defp lodging_changeset(%{"location" => %{"lat" => lat, "lon" => lon}} = lodging),
    do: Lodging.changeset(%Lodging{lat: lat / 1, lon: lon / 1}, lodging)

  defp leg_changeset(leg) do
    %Leg{}
    |> Leg.changeset(leg)
    |> Ecto.Changeset.put_assoc(:stops, positioned(leg["stops"], &stop_changeset/1))
  end

  # JSON numbers may arrive as integers; the schema already checked the range.
  defp stop_changeset(%{"location" => %{"lat" => lat, "lon" => lon}} = stop),
    do: Stop.changeset(%Stop{lat: lat / 1, lon: lon / 1}, stop)

  defp positioned(items, to_changeset) do
    items
    |> Enum.with_index(1)
    |> Enum.map(fn {item, position} ->
      item |> to_changeset.() |> Ecto.Changeset.put_change(:position, position)
    end)
  end

  defp changeset_problems(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> flatten_errors("#/trip")
  end

  defp flatten_errors(errors, path) when is_map(errors) do
    Enum.flat_map(errors, fn {key, value} -> flatten_errors(value, "#{path}/#{key}") end)
  end

  defp flatten_errors([message | _] = messages, path) when is_binary(message),
    do: Enum.map(messages, &"#{path}: #{&1}")

  defp flatten_errors(children, path) when is_list(children) do
    children
    |> Enum.with_index()
    |> Enum.flat_map(fn {child, i} -> flatten_errors(child, "#{path}/#{i}") end)
  end

  defp compact(map), do: map |> Enum.reject(fn {_key, value} -> is_nil(value) end) |> Map.new()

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
  defp changeset_for(%Contact{} = contact, attrs), do: change_contact(contact, attrs)

  defp clamp(_position, 0), do: 1
  defp clamp(position, count), do: position |> max(1) |> min(count)

  defp require_owner(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})
end
