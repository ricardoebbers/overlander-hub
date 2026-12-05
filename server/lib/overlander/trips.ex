defmodule Overlander.Trips do
  @moduledoc """
  Trip admin (AD-01, AD-02, AD-03, AD-07, AD-08, AD-10, AD-11): trips, their
  days (border days and the document kinds each requires, the stay that
  starts on each, the roads each uses and the candidates compared for it),
  the legs of each day and the stops of each leg, the trip's
  contacts (and the nearest of them on the road), travellers and documents,
  its "before departure" list, the places where it could stop for the night and
  a proposed split of them into days (#119), the stays and help OpenStreetMap
  has around each night's town, added as candidates and contacts (#204), the holiday calendar a border
  day's expected wait is estimated from (#121, `Trips.BorderWait`), and the
  whole trip as a JSON file. Only the owner
  changes them; readers see the trip in progress on the dashboard
  (`Overlander.Dashboard`).

  Days, legs and stops keep a 1-based `position` among their siblings. Adding
  appends; moving and deleting renumber the siblings in one transaction (the
  uniqueness check is deferred to commit).

  Whenever a leg's stops change, `Overlander.Trips.RouteLeg` is enqueued to
  find the road between them (#145); whenever the overnight places change, to
  find the road between each two (#119).

  Every change the owner makes here writes a line of the trip's history
  (`Overlander.Trips.Change`) in the same transaction (#10, ADR 0021); a
  removal keeps what it took away, so `undo_change/2` can put it back.
  """

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Query

  alias Ecto.Multi
  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Trip, as: TripContract
  alias Overlander.Health
  alias Overlander.Notifications
  alias Overlander.Repo
  alias Overlander.Telemetry

  alias Overlander.Trips.{
    Change,
    ChecklistItem,
    Contact,
    Day,
    DaySplit,
    Document,
    Holiday,
    Leg,
    Lodging,
    OvernightPlace,
    Overpass,
    Requirement,
    Road,
    RouteLeg,
    SplitLimits,
    StayCandidate,
    Stop,
    Traveller,
    Trip
  }

  @type item ::
          Day.t()
          | Leg.t()
          | Stop.t()
          | Lodging.t()
          | Contact.t()
          | Document.t()
          | Requirement.t()
          | Traveller.t()
          | Road.t()
          | StayCandidate.t()
          | OvernightPlace.t()
          | Holiday.t()

  # ── Trips ──────────────────────────────────────────────────────────────

  @doc "All trips, newest first (owner only)."
  @spec list_trips(Scope.t()) :: [Trip.t()]
  def list_trips(%Scope{} = scope) do
    if Scope.owner?(scope),
      do: Repo.all(from t in Trip, order_by: [desc: t.inserted_at, desc: t.id]),
      else: []
  end

  @doc """
  A trip with its contacts, travellers, documents, holidays, checklist items
  (removed ones too), overnight places in order, days (with their lodging,
  requirements, roads and stay candidates, favourites first), legs and stops
  in order, or nil.
  """
  @spec get_trip(Scope.t(), integer() | String.t()) :: Trip.t() | nil
  def get_trip(%Scope{} = scope, id) do
    if Scope.owner?(scope) do
      Trip
      |> Repo.get(id)
      |> Repo.preload([
        :contacts,
        :travellers,
        :documents,
        :holidays,
        :checklist_items,
        :overnight_places,
        days: [:lodging, :requirements, :roads, :stay_candidates, legs: :stops]
      ])
    end
  end

  @doc "Changeset for the trip form."
  def change_trip(%Trip{} = trip, attrs \\ %{}), do: Trip.changeset(trip, attrs)

  @spec create_trip(Scope.t(), map()) :: {:ok, Trip.t()} | {:error, term()}
  def create_trip(%Scope{} = scope, attrs) do
    with :ok <- require_owner(scope) do
      tracked(fn -> %Trip{} |> Trip.changeset(attrs) |> Repo.insert() end, added(scope))
    end
  end

  @doc """
  Updates name, departure or time zone. Day dates follow the departure
  automatically because they are derived, never stored (AD-10).
  """
  @spec update_trip(Scope.t(), Trip.t(), map()) :: {:ok, Trip.t()} | {:error, term()}
  def update_trip(%Scope{} = scope, %Trip{} = trip, attrs) do
    with :ok <- require_owner(scope) do
      tracked(fn -> trip |> Trip.changeset(attrs) |> Repo.update() end, edited(scope, trip))
    end
  end

  # ── State (AD-11) ──────────────────────────────────────────────────────

  @doc "\"Iniciar viagem\": planned → in progress."
  @spec start_trip(Scope.t(), Trip.t(), DateTime.t()) :: {:ok, Trip.t()} | {:error, term()}
  def start_trip(%Scope{} = scope, %Trip{} = trip, now \\ DateTime.utc_now()) do
    with :ok <- require_owner(scope) do
      transition(trip, "planned", "in_progress", now, scope)
    end
  end

  @doc "\"Encerrar viagem\": in progress → finished."
  @spec finish_trip(Scope.t(), Trip.t(), DateTime.t()) :: {:ok, Trip.t()} | {:error, term()}
  def finish_trip(%Scope{} = scope, %Trip{} = trip, now \\ DateTime.utc_now()) do
    with :ok <- require_owner(scope) do
      transition(trip, "in_progress", "finished", now, scope)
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
      case transition(trip, "planned", "in_progress", now, nil) do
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
  the day's driving starts or after it ends). Dates and hours are wall-clock
  times: the date and the start in the zone the day starts in, the end in the
  zone it ends in (`Day.zones/2`).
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
    |> Enum.any?(fn {trip, day} -> driving_hours?(trip, day, now) end)
    |> if(do: :road, else: :parked)
  end

  @doc "The trip in progress (the latest started, should there be more than one), or nil."
  @spec trip_in_progress() :: Trip.t() | nil
  def trip_in_progress do
    Repo.one(
      from t in Trip,
        where: t.state == "in_progress",
        order_by: [desc: t.started_at, desc: t.id],
        limit: 1
    )
  end

  @doc "The day of `trip` that falls on `date`, with its legs and stops in order, or nil."
  @spec day_on(Trip.t(), Date.t()) :: Day.t() | nil
  def day_on(%Trip{departure_date: nil}, _date), do: nil

  def day_on(%Trip{id: id, departure_date: departure}, date) do
    position = Date.diff(date, departure) + 1

    from(d in Day, where: d.trip_id == ^id and d.position == ^position)
    |> Repo.one()
    |> Repo.preload(legs: :stops)
  end

  # From the start (or midnight) until the end (or the next midnight) of the
  # day's date, each read on the wall clock of the zone it is in.
  defp driving_hours?(trip, %Day{} = day, now) do
    date = Trip.day_date(trip, day.position)
    {start_zone, end_zone} = Day.zones(day, trip)

    until =
      if day.drive_end,
        do: NaiveDateTime.new!(date, day.drive_end),
        else: NaiveDateTime.new!(Date.add(date, 1), ~T[00:00:00])

    NaiveDateTime.compare(local(now, start_zone), date_time(date, day.drive_start)) != :lt and
      NaiveDateTime.compare(local(now, end_zone), until) == :lt
  end

  defp date_time(date, nil), do: NaiveDateTime.new!(date, ~T[00:00:00])
  defp date_time(date, time), do: NaiveDateTime.new!(date, time)

  defp local(now, zone), do: now |> DateTime.shift_zone!(zone) |> DateTime.to_naive()

  # Conditional update so a button press and the autostart tick cannot both
  # win. The trip start/end notifications (#144) are queued in the same
  # transaction: a state change never goes unannounced, nor the reverse; so is
  # its history line, without a person when the ticker started it.
  defp transition(%Trip{id: id}, from, to, now, scope) do
    {stamp, action} =
      if to == "in_progress", do: {:started_at, "started"}, else: {:finished_at, "finished"}

    at = DateTime.truncate(now, :second)

    Repo.transact(fn ->
      from(t in Trip, where: t.id == ^id and t.state == ^from, select: t)
      |> Repo.update_all(set: [{:state, to}, {stamp, at}, {:updated_at, at}])
      |> case do
        {1, [trip]} ->
          :ok = Notifications.trip_changed(trip, now)
          record(scope, trip, action)
          {:ok, trip}

        _ ->
          {:error, :invalid_state}
      end
    end)
  end

  # ── Days, legs, stops ──────────────────────────────────────────────────

  @doc "Appends a day to the trip."
  @spec add_day(Scope.t(), Trip.t(), map()) :: {:ok, Day.t()} | {:error, term()}
  def add_day(%Scope{} = scope, %Trip{id: trip_id} = trip, attrs \\ %{}) do
    with :ok <- require_owner(scope) do
      changeset = %Day{} |> Day.changeset(attrs) |> Day.validate_driving_hours(trip)

      tracked(
        fn -> insert_last(%Day{trip_id: trip_id}, changeset, :trip_id, trip_id) end,
        added(scope)
      )
    end
  end

  @doc "Appends a leg to a day."
  @spec add_leg(Scope.t(), Day.t(), map()) :: {:ok, Leg.t()} | {:error, term()}
  def add_leg(%Scope{} = scope, %Day{id: day_id}, attrs) do
    with :ok <- require_owner(scope) do
      tracked(
        fn ->
          insert_last(%Leg{day_id: day_id}, Leg.changeset(%Leg{}, attrs), :day_id, day_id)
        end,
        added(scope)
      )
    end
  end

  @doc "Appends a stop to a leg."
  @spec add_stop(Scope.t(), Leg.t(), map()) :: {:ok, Stop.t()} | {:error, term()}
  def add_stop(%Scope{} = scope, %Leg{id: leg_id}, attrs) do
    with :ok <- require_owner(scope),
         {:ok, stop} <-
           tracked(
             fn ->
               insert_last(%Stop{leg_id: leg_id}, Stop.changeset(%Stop{}, attrs), :leg_id, leg_id)
             end,
             added(scope)
           ) do
      reroute(stop)
      {:ok, stop}
    end
  end

  @doc """
  Appends a stop to a day's last leg, or to a new leg named after the day when
  it has none (#205), all or nothing: the owner adds stops to a day without
  making a leg first.
  """
  @spec add_day_stop(Scope.t(), Day.t(), map()) :: {:ok, Stop.t()} | {:error, term()}
  def add_day_stop(%Scope{} = scope, %Day{id: day_id} = day, attrs) do
    Repo.transact(fn ->
      # Two first stops at once (two tabs) must not each make a leg.
      from(d in Day, where: d.id == ^day_id, lock: "FOR UPDATE") |> Repo.one()
      last_leg = from(l in Leg, where: l.day_id == ^day_id, order_by: [desc: :position], limit: 1)

      with {:ok, leg} <- last_leg_or_new(scope, day, Repo.one(last_leg)),
           do: add_stop(scope, leg, attrs)
    end)
  end

  defp last_leg_or_new(scope, day, nil),
    do: add_leg(scope, day, %{name: day.title || gettext("Day %{n}", n: day.position)})

  defp last_leg_or_new(_scope, _day, leg), do: {:ok, leg}

  @doc """
  Asks for a leg's road again at once after its last request got no answer
  (#205), rather than at the job's next attempt: the leg shows "being looked
  up" again.
  """
  @spec retry_route(Scope.t(), Leg.t()) :: :ok | {:error, :forbidden}
  def retry_route(%Scope{} = scope, %Leg{id: leg_id}) do
    with :ok <- require_owner(scope) do
      from(l in Leg, where: l.id == ^leg_id) |> Repo.update_all(set: [route_failed_key: nil])

      # The job waiting for its next attempt runs now; without one, a new one
      # is queued, unless one is already queued or asking.
      from(j in Oban.Job,
        where:
          j.worker == ^inspect(RouteLeg) and j.state == "retryable" and
            fragment("?->>'leg_id' = ?", j.args, ^Integer.to_string(leg_id))
      )
      |> Oban.retry_all_jobs()

      %{leg_id: leg_id}
      |> RouteLeg.new(
        unique: [keys: [:leg_id], states: [:available, :scheduled, :executing], period: :infinity]
      )
      |> Oban.insert()

      :ok
    end
  end

  @doc "Appends a road to the roads a day uses (#122)."
  @spec add_road(Scope.t(), Day.t(), map()) :: {:ok, Road.t()} | {:error, term()}
  def add_road(%Scope{} = scope, %Day{id: day_id}, attrs) do
    with :ok <- require_owner(scope) do
      tracked(
        fn ->
          insert_last(%Road{day_id: day_id}, Road.changeset(%Road{}, attrs), :day_id, day_id)
        end,
        added(scope)
      )
    end
  end

  @doc """
  Appends a leg and its stops, in order, all or nothing: a leg read from a
  Google Maps link (#104).
  """
  @spec add_leg_with_stops(Scope.t(), Day.t(), map(), [map()]) ::
          {:ok, Leg.t()} | {:error, term()}
  def add_leg_with_stops(%Scope{} = scope, %Day{} = day, leg_attrs, stops_attrs) do
    Repo.transact(fn ->
      with {:ok, leg} <- add_leg(scope, day, leg_attrs) do
        Enum.reduce_while(stops_attrs, {:ok, leg}, &add_stop_or_halt(scope, &1, &2))
      end
    end)
  end

  defp add_stop_or_halt(scope, attrs, {:ok, leg} = ok) do
    case add_stop(scope, leg, attrs) do
      {:ok, _stop} -> {:cont, ok}
      error -> {:halt, error}
    end
  end

  @doc "Starts a stay on a day. Refused when it shares a night with another stay of the trip."
  @spec add_lodging(Scope.t(), Day.t(), map()) :: {:ok, Lodging.t()} | {:error, term()}
  def add_lodging(%Scope{} = scope, %Day{} = day, attrs) do
    with :ok <- require_owner(scope) do
      changeset =
        %Lodging{day_id: day.id}
        |> Lodging.changeset(attrs)
        |> Ecto.Changeset.unique_constraint(:day_id)
        |> check_stay(day)

      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc "Adds a place to compare for the stay that starts on a day (#120)."
  @spec add_stay_candidate(Scope.t(), Day.t(), map()) ::
          {:ok, StayCandidate.t()} | {:error, term()}
  def add_stay_candidate(%Scope{} = scope, %Day{id: day_id}, attrs) do
    with :ok <- require_owner(scope) do
      changeset = StayCandidate.changeset(%StayCandidate{day_id: day_id}, attrs)
      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc "Appends a place where the car could stop for the night (#119)."
  @spec add_overnight_place(Scope.t(), Trip.t(), map()) ::
          {:ok, OvernightPlace.t()} | {:error, term()}
  def add_overnight_place(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope),
         {:ok, place} <-
           tracked(
             fn ->
               insert_last(
                 %OvernightPlace{trip_id: trip_id},
                 OvernightPlace.changeset(%OvernightPlace{}, attrs),
                 :trip_id,
                 trip_id
               )
             end,
             added(scope)
           ) do
      reroute(place)
      {:ok, place}
    end
  end

  @doc "Adds a contact to the trip."
  @spec add_contact(Scope.t(), Trip.t(), map()) :: {:ok, Contact.t()} | {:error, term()}
  def add_contact(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope) do
      changeset = Contact.changeset(%Contact{trip_id: trip_id}, attrs)
      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc "Adds a public holiday or a school-holiday period to the trip's calendar (#121)."
  @spec add_holiday(Scope.t(), Trip.t(), map()) :: {:ok, Holiday.t()} | {:error, term()}
  def add_holiday(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope) do
      changeset = Holiday.changeset(%Holiday{trip_id: trip_id}, attrs)
      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc "Puts someone (a person, the pet or the car) on the trip's list of travellers."
  @spec add_traveller(Scope.t(), Trip.t(), map()) :: {:ok, Traveller.t()} | {:error, term()}
  def add_traveller(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope) do
      changeset = Traveller.changeset(%Traveller{trip_id: trip_id}, attrs)
      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc """
  Adds a document to the trip. Refused when it expires before a border day
  that requires its kind.
  """
  @spec add_document(Scope.t(), Trip.t(), map()) :: {:ok, Document.t()} | {:error, term()}
  def add_document(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope) do
      changeset = %Document{trip_id: trip_id} |> Document.changeset(attrs) |> check_expiry()
      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc "A border day requires a document kind. Only border days require documents."
  @spec add_requirement(Scope.t(), Day.t(), map()) :: {:ok, Requirement.t()} | {:error, term()}
  def add_requirement(%Scope{} = scope, %Day{} = day, attrs) do
    with :ok <- require_owner(scope) do
      changeset = Requirement.changeset(%Requirement{day_id: day.id}, attrs)

      changeset =
        if day.is_border_day,
          do: changeset,
          else:
            Ecto.Changeset.add_error(
              changeset,
              :document_kind,
              dgettext_noop("errors", "only a border day requires documents")
            )

      tracked(fn -> Repo.insert(changeset) end, added(scope))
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

  @doc """
  The trip's road distance and driving time (#112), from what each leg's road
  gives now (`Leg.drive/1`), never a straight-line guess. A driving day here
  is a day with a leg of two stops or more.

    * `days`: day id → `%{metres, seconds, short}` for each driving day whose
      legs all have a road; `short` is the seconds its driving hours
      (`Day.driving_seconds/2`) lack, or nil when the driving fits;
    * `metres`, `seconds`: the sums over the legs that have a road;
    * `missing`: legs of two stops or more without one (not known yet, or no
      road found), so the sums are only the trip's when it is 0;
    * `driving_days`.
  """
  @spec road_figures(Trip.t()) :: %{
          days: %{integer() => %{metres: integer(), seconds: integer(), short: integer() | nil}},
          metres: integer(),
          seconds: integer(),
          missing: non_neg_integer(),
          driving_days: non_neg_integer()
        }
  def road_figures(%Trip{days: days} = trip) do
    driving = for day <- days, drives = legs_drive(day), drives != [], do: {day, drives}
    known = for {_day, drives} <- driving, {_, _} = drive <- drives, do: drive

    complete =
      for {day, drives} <- driving,
          Enum.all?(drives, &is_tuple/1),
          into: %{},
          do: {day.id, day_figures(day, trip, drives)}

    %{
      days: complete,
      metres: known |> Enum.map(&elem(&1, 0)) |> Enum.sum(),
      seconds: known |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
      missing: Enum.sum_by(driving, fn {_day, drives} -> length(drives) end) - length(known),
      driving_days: length(driving)
    }
  end

  defp legs_drive(%Day{legs: legs}), do: for(leg <- legs, drive = Leg.drive(leg), do: drive)

  # Compared in whole minutes, as the page shows times: never "0 min short".
  defp day_figures(day, trip, drives) do
    seconds = drives |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    hours = Day.driving_seconds(day, trip)
    short = hours && round(seconds / 60) * 60 - hours

    %{
      metres: drives |> Enum.map(&elem(&1, 0)) |> Enum.sum(),
      seconds: seconds,
      short: if(short && short > 0, do: short)
    }
  end

  @doc """
  Border day id → what its requirements lack (ADR 0012):

    * `{:missing, kind}` when the trip has no document of that kind;
    * `{:lacks, kind, traveller}` for each traveller the kind concerns who
      holds none of it. A kind concerns the travellers of each holder type
      its documents have (a person's passport: every person on the list).
      A document is a traveller's when its holder type is theirs and its
      holder's name is theirs, or it has no name and they are the only one
      of their type. With nobody on the list, any document of the kind does;
    * `{:expires, document}` for each document of that kind that expires
      before the day.

  Saving a document refuses the last case, but adding a requirement or
  moving days or the departure afterwards can still create it, so the
  editor shows them. While the departure is undecided, days have no date
  and expiry does not count.
  """
  @spec uncovered_requirements(Trip.t()) :: %{
          integer() => [
            {:missing, String.t()}
            | {:lacks, String.t(), Traveller.t()}
            | {:expires, Document.t()}
          ]
        }
  def uncovered_requirements(%Trip{days: days} = trip) do
    for %Day{is_border_day: true} = day <- days,
        gaps = requirement_gaps(day.requirements, trip, Trip.day_date(trip, day.position)),
        gaps != [],
        into: %{},
        do: {day.id, gaps}
  end

  @doc """
  Border days still ahead whose requirements lack a document (see
  `uncovered_requirements/1`), for the health board: `{trip, day position,
  gaps}` for every trip not finished, in day order. A day is ahead until its
  date has passed in the zone it ends in (`Day.zones/2`), or while the
  departure is undecided. Owner only.
  """
  @spec document_gaps(Scope.t(), DateTime.t()) :: [{Trip.t(), pos_integer(), list()}]
  def document_gaps(%Scope{} = scope, now \\ DateTime.utc_now()) do
    if Scope.owner?(scope) do
      from(t in Trip, where: t.state != "finished", order_by: t.id)
      |> Repo.all()
      |> Repo.preload([:travellers, :documents, days: :requirements])
      |> Enum.flat_map(&upcoming_gaps(&1, now))
    else
      []
    end
  end

  defp upcoming_gaps(trip, now) do
    gaps = uncovered_requirements(trip)

    for day <- trip.days,
        Map.has_key?(gaps, day.id),
        date = Trip.day_date(trip, day.position),
        date == nil or Date.compare(date, today(now, day, trip)) != :lt,
        do: {trip, day.position, gaps[day.id]}
  end

  defp today(now, day, trip) do
    {_start, end_zone} = Day.zones(day, trip)
    now |> DateTime.shift_zone!(end_zone) |> DateTime.to_date()
  end

  defp requirement_gaps(requirements, trip, date),
    do: Enum.flat_map(requirements, &kind_gaps(&1.document_kind, trip, date))

  defp kind_gaps(kind, %Trip{documents: documents, travellers: travellers}, date) do
    case Enum.filter(documents, &(&1.kind == kind)) do
      [] ->
        [{:missing, kind}]

      of_kind ->
        holder_types = Enum.map(of_kind, & &1.owner)

        lacking =
          for traveller <- travellers,
              traveller.type in holder_types,
              not Enum.any?(of_kind, &holds?(traveller, &1, travellers)),
              do: {:lacks, kind, traveller}

        lacking ++
          for document <- of_kind, expires_before?(document, date), do: {:expires, document}
    end
  end

  # A document with no holder's name can only be the one traveller of its type.
  defp holds?(traveller, %Document{owner: type, owner_name: nil}, travellers),
    do: traveller.type == type and Enum.count(travellers, &(&1.type == type)) == 1

  defp holds?(traveller, %Document{owner: type, owner_name: name}, _travellers),
    do: traveller.type == type and traveller.name == name

  defp expires_before?(%Document{valid_until: until}, date),
    do: until != nil and date != nil and Date.compare(until, date) == :lt

  @doc "Changeset for a day, leg, stop, lodging, contact, traveller, document, requirement or road form."
  def change_day(%Day{} = day, attrs \\ %{}), do: Day.changeset(day, attrs)
  def change_leg(%Leg{} = leg, attrs \\ %{}), do: Leg.changeset(leg, attrs)

  def change_stop(%Stop{} = stop, attrs \\ %{}),
    do: Stop.changeset(%{stop | coordinates: Stop.coordinates_text(stop)}, attrs)

  def change_lodging(%Lodging{} = lodging, attrs \\ %{}),
    do: Lodging.changeset(%{lodging | coordinates: Stop.coordinates_text(lodging)}, attrs)

  def change_contact(%Contact{} = contact, attrs \\ %{}),
    do: Contact.changeset(%{contact | coordinates: Stop.coordinates_text(contact)}, attrs)

  def change_stay_candidate(%StayCandidate{} = candidate, attrs \\ %{}) do
    supermarkets =
      for market <- candidate.supermarkets,
          do: %{market | coordinates: Stop.coordinates_text(market)}

    StayCandidate.changeset(
      %{candidate | coordinates: Stop.coordinates_text(candidate), supermarkets: supermarkets},
      attrs
    )
  end

  def change_overnight_place(%OvernightPlace{} = place, attrs \\ %{}),
    do: OvernightPlace.changeset(%{place | coordinates: Stop.coordinates_text(place)}, attrs)

  def change_document(%Document{} = document, attrs \\ %{}),
    do: Document.changeset(document, attrs)

  def change_traveller(%Traveller{} = traveller, attrs \\ %{}),
    do: Traveller.changeset(traveller, attrs)

  def change_requirement(%Requirement{} = requirement, attrs \\ %{}),
    do: Requirement.changeset(requirement, attrs)

  def change_road(%Road{} = road, attrs \\ %{}), do: Road.changeset(road, attrs)

  def change_holiday(%Holiday{} = holiday, attrs \\ %{}),
    do: Holiday.changeset(holiday, attrs)

  @doc "Edits a day, leg, stop, lodging, stay candidate, contact, document, road or holiday."
  @spec update_item(Scope.t(), item(), map()) :: {:ok, item()} | {:error, term()}
  def update_item(%Scope{} = scope, %Day{} = day, attrs) do
    with :ok <- require_owner(scope) do
      changeset =
        day
        |> Day.changeset(attrs)
        |> Day.validate_driving_hours(Repo.get!(Trip, day.trip_id))
        |> keep_requirements()

      tracked(fn -> Repo.update(changeset) end, edited(scope, day))
    end
  end

  def update_item(%Scope{} = scope, %Document{} = document, attrs) do
    with :ok <- require_owner(scope) do
      changeset = document |> Document.changeset(attrs) |> check_expiry()
      tracked(fn -> Repo.update(changeset) end, edited(scope, document))
    end
  end

  def update_item(%Scope{} = scope, %Lodging{} = lodging, attrs) do
    with :ok <- require_owner(scope) do
      changeset =
        lodging
        |> change_lodging(attrs)
        |> unmark_picked()
        |> check_stay(Repo.get!(Day, lodging.day_id))

      tracked(fn -> Repo.update(changeset) end, edited(scope, lodging))
    end
  end

  def update_item(%Scope{} = scope, %Stop{} = stop, attrs) do
    with :ok <- require_owner(scope),
         {:ok, stop} <-
           tracked(fn -> stop |> change_stop(attrs) |> Repo.update() end, edited(scope, stop)) do
      reroute(stop)
      {:ok, stop}
    end
  end

  def update_item(%Scope{} = scope, %OvernightPlace{} = place, attrs) do
    with :ok <- require_owner(scope),
         {:ok, place} <-
           tracked(
             fn -> place |> change_overnight_place(attrs) |> Repo.update() end,
             edited(scope, place)
           ) do
      reroute(place)
      {:ok, place}
    end
  end

  def update_item(%Scope{} = scope, item, attrs) do
    with :ok <- require_owner(scope) do
      tracked(fn -> item |> changeset_for(attrs) |> Repo.update() end, edited(scope, item))
    end
  end

  @doc """
  Deletes a day, leg, stop or overnight place (and what it holds) or road and
  closes the gap; or a lodging, stay candidate (a stay picked from it stays),
  contact, traveller, document, requirement or holiday. Its history line keeps what it
  took away, for `undo_change/2`.
  """
  @spec delete_item(Scope.t(), item()) :: {:ok, item()} | {:error, term()}
  def delete_item(%Scope{} = scope, %schema{} = item)
      when schema in [Lodging, StayCandidate, Contact, Traveller, Document, Requirement, Holiday] do
    with :ok <- require_owner(scope) do
      Repo.transact(fn ->
        record(scope, item, "removed", snapshot: snapshot(item))
        Repo.delete(item)
      end)
    end
  end

  def delete_item(%Scope{} = scope, item) do
    with :ok <- require_owner(scope) do
      {parent_field, parent_id} = parent_of(item)

      Multi.new()
      # Before anything goes, so the snapshot holds all of it.
      |> Multi.run(:history, fn _repo, _ ->
        {:ok, record(scope, item, "removed", snapshot: snapshot(item))}
      end)
      |> delete_ticks(item)
      |> Multi.delete(:deleted, item)
      |> Multi.run(:renumber, fn repo, _ ->
        renumber(repo, item.__struct__, parent_field, parent_id, & &1)
      end)
      |> Repo.transact()
      |> case do
        {:ok, %{deleted: deleted}} ->
          reroute(deleted)
          {:ok, deleted}

        {:error, _step, reason, _} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Moves a day, leg, stop, road or overnight place to `new_position` among its siblings (1-based,
  clamped to the valid range) and renumbers the rest.
  """
  @spec move_item(Scope.t(), item(), integer()) :: :ok | {:error, term()}
  def move_item(%Scope{} = scope, item, new_position) when is_integer(new_position) do
    with :ok <- require_owner(scope) do
      {parent_field, parent_id} = parent_of(item)

      Repo.transact(fn repo ->
        {:ok, count} =
          renumber(
            repo,
            item.__struct__,
            parent_field,
            parent_id,
            &place(&1, item.id, new_position)
          )

        record_move(scope, item, clamp(new_position, count))
        {:ok, count}
      end)
      |> case do
        {:ok, _} -> reroute(item)
        error -> error
      end
    end
  end

  defp record_move(_scope, %{position: same}, same), do: :ok

  defp record_move(scope, item, to),
    do: record(scope, item, "moved", diff: %{"position" => [item.position, to]})

  @doc "An item of a trip by type and id, or nil when it belongs elsewhere."
  @spec get_item(
          Trip.t(),
          :day
          | :leg
          | :stop
          | :lodging
          | :stay_candidate
          | :contact
          | :traveller
          | :document
          | :requirement
          | :road
          | :checklist_item
          | :overnight_place
          | :holiday,
          integer() | String.t()
        ) :: item() | ChecklistItem.t() | nil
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

  def get_item(%Trip{id: trip_id}, :stay_candidate, id),
    do:
      Repo.one(
        from c in StayCandidate,
          join: d in assoc(c, :day),
          where: c.id == ^id and d.trip_id == ^trip_id
      )

  def get_item(%Trip{id: trip_id}, :contact, id),
    do: Repo.one(from c in Contact, where: c.id == ^id and c.trip_id == ^trip_id)

  def get_item(%Trip{id: trip_id}, :traveller, id),
    do: Repo.one(from t in Traveller, where: t.id == ^id and t.trip_id == ^trip_id)

  def get_item(%Trip{id: trip_id}, :document, id),
    do: Repo.one(from d in Document, where: d.id == ^id and d.trip_id == ^trip_id)

  def get_item(%Trip{id: trip_id}, :requirement, id),
    do:
      Repo.one(
        from r in Requirement,
          join: d in assoc(r, :day),
          where: r.id == ^id and d.trip_id == ^trip_id
      )

  def get_item(%Trip{id: trip_id}, :road, id),
    do:
      Repo.one(
        from r in Road,
          join: d in assoc(r, :day),
          where: r.id == ^id and d.trip_id == ^trip_id
      )

  def get_item(%Trip{id: trip_id}, :checklist_item, id),
    do:
      Repo.one(
        from i in ChecklistItem,
          where: i.id == ^id and i.trip_id == ^trip_id and i.applies_to == "before_departure"
      )

  def get_item(%Trip{id: trip_id}, :overnight_place, id),
    do: Repo.one(from p in OvernightPlace, where: p.id == ^id and p.trip_id == ^trip_id)

  def get_item(%Trip{id: trip_id}, :holiday, id),
    do: Repo.one(from h in Holiday, where: h.id == ^id and h.trip_id == ^trip_id)

  # ── Documents ──────────────────────────────────────────────────────────

  # The trip is read again, so a departure changed elsewhere counts.
  defp check_expiry(changeset) do
    kind = Ecto.Changeset.get_field(changeset, :kind)
    until = Ecto.Changeset.get_field(changeset, :valid_until)
    trip_id = Ecto.Changeset.get_field(changeset, :trip_id)

    with true <- kind != nil and until != nil,
         %Trip{departure_date: %Date{}} = trip <- Repo.get(Trip, trip_id),
         position when is_integer(position) <- first_day_after(trip, kind, until) do
      Ecto.Changeset.add_error(
        changeset,
        :valid_until,
        dgettext_noop("errors", "expires before day %{day}, a border day that requires it"),
        day: position
      )
    else
      _ -> changeset
    end
  end

  defp first_day_after(trip, kind, until) do
    from(r in Requirement,
      join: d in assoc(r, :day),
      where: d.trip_id == ^trip.id and r.document_kind == ^kind,
      order_by: d.position,
      select: d.position
    )
    |> Repo.all()
    |> Enum.find(&(Date.compare(until, Trip.day_date(trip, &1)) == :lt))
  end

  # Clearing the mark would leave requirements that nothing checks any more.
  defp keep_requirements(changeset) do
    if Ecto.Changeset.get_change(changeset, :is_border_day) == false and
         Repo.exists?(from r in Requirement, where: r.day_id == ^changeset.data.id) do
      Ecto.Changeset.add_error(
        changeset,
        :is_border_day,
        dgettext_noop("errors", "remove the documents this day requires first")
      )
    else
      changeset
    end
  end

  # ── Stays ──────────────────────────────────────────────────────────────

  @doc """
  Makes a candidate its day's stay (#120), under the lodging's rules (nights,
  no night shared with another stay). A stay already on the day is replaced
  by the candidate's name, place, nights, address, phone, link, pets and
  parking; its check-in and check-out times are cleared, since they were the
  other place's (picking the same candidate again keeps them). The candidates
  stay as they are, so another can be picked later.
  """
  @spec pick_stay_candidate(Scope.t(), StayCandidate.t()) ::
          {:ok, Lodging.t()} | {:error, term()}
  def pick_stay_candidate(%Scope{} = scope, %StayCandidate{} = candidate) do
    with :ok <- require_owner(scope),
         %Day{} = day <- Repo.get(Day, candidate.day_id) || {:error, :not_found} do
      stay = Repo.get_by(Lodging, day_id: day.id) || %Lodging{day_id: day.id}
      # Picking the same place again (after editing the candidate) keeps its times.
      same? = stay.stay_candidate_id == candidate.id

      changeset =
        stay
        |> Lodging.changeset(%{
          name: candidate.name,
          coordinates: Stop.coordinates_text(candidate),
          nights: candidate.nights,
          check_in: if(same?, do: stay.check_in),
          check_out: if(same?, do: stay.check_out),
          address: candidate.address,
          phone: candidate.phone,
          booking_url: candidate.booking_url,
          pet_policy: candidate.pet_policy,
          parking: candidate.parking
        })
        |> Ecto.Changeset.put_change(:stay_candidate_id, candidate.id)
        |> Ecto.Changeset.foreign_key_constraint(:stay_candidate_id)
        |> Ecto.Changeset.unique_constraint(:day_id)
        |> check_stay(day)

      # A stay it replaced keeps what it was in the line.
      tracked(fn -> Repo.insert_or_update(changeset) end, &record_pick(scope, stay, &1))
    end
  end

  defp record_pick(scope, %Lodging{id: nil}, picked), do: record(scope, picked, "picked")

  # Picking the chosen candidate again with nothing new writes no line.
  defp record_pick(scope, replaced, picked) do
    case Change.diff(replaced, picked) do
      diff when diff == %{} -> :ok
      diff -> record(scope, picked, "picked", diff: diff)
    end
  end

  # A stay edited by hand is no longer what its candidate says, so the
  # candidate stops showing as chosen and can be picked again.
  @picked_fields ~w(name lat lon nights address phone booking_url pet_policy parking)a

  defp unmark_picked(changeset) do
    if Enum.any?(@picked_fields, &Map.has_key?(changeset.changes, &1)),
      do: Ecto.Changeset.put_change(changeset, :stay_candidate_id, nil),
      else: changeset
  end

  defp check_stay(changeset, %Day{id: day_id, trip_id: trip_id, position: position}) do
    case Ecto.Changeset.get_field(changeset, :nights) do
      nights when is_integer(nights) and nights > 0 ->
        add_overlap_error(changeset, {position, nights}, day_id, trip_id)

      _ ->
        changeset
    end
  end

  defp add_overlap_error(changeset, stay, day_id, trip_id) do
    case stay_overlap(stay, day_id, trip_id) do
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

  # The start day of another stay of the trip that shares a night with `stay`
  # ({start day, nights}) on the day `day_id`, or nil.
  defp stay_overlap(stay, day_id, trip_id) do
    others =
      from(l in Lodging,
        join: d in assoc(l, :day),
        where: d.trip_id == ^trip_id and d.id != ^day_id,
        order_by: d.position,
        select: {d.position, l.nights}
      )
      |> Repo.all()

    overlap(stay, others)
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

  # ── Before departure (#116) ────────────────────────────────────────────

  # An item due within this many days comes right after the overdue ones.
  @soon_days 7

  @doc "Adds an item to the trip's \"before departure\" list."
  @spec add_checklist_item(Scope.t(), Trip.t(), map()) ::
          {:ok, ChecklistItem.t()} | {:error, term()}
  def add_checklist_item(%Scope{} = scope, %Trip{id: trip_id}, attrs) do
    with :ok <- require_owner(scope) do
      changeset =
        %ChecklistItem{trip_id: trip_id} |> ChecklistItem.changeset(attrs) |> check_day()

      tracked(fn -> Repo.insert(changeset) end, added(scope))
    end
  end

  @doc "Changeset for the checklist item form."
  def change_checklist_item(%ChecklistItem{} = item, attrs \\ %{}),
    do: ChecklistItem.changeset(item, attrs)

  @doc "Edits an item's text, category or deadline."
  @spec update_checklist_item(Scope.t(), ChecklistItem.t(), map()) ::
          {:ok, ChecklistItem.t()} | {:error, term()}
  def update_checklist_item(%Scope{} = scope, %ChecklistItem{} = item, attrs) do
    with :ok <- require_owner(scope) do
      changeset = item |> ChecklistItem.changeset(attrs) |> check_day()
      tracked(fn -> Repo.update(changeset) end, edited(scope, item))
    end
  end

  # Forced, so a copy read before another tab changed it still sets the value.
  # Not history: progress on the list, not a change to the plan (ADR 0021).
  @doc "Ticks an item (`done` true) or unticks it."
  @spec tick_checklist_item(Scope.t(), ChecklistItem.t(), boolean()) ::
          {:ok, ChecklistItem.t()} | {:error, term()}
  def tick_checklist_item(%Scope{} = scope, %ChecklistItem{} = item, done)
      when is_boolean(done) do
    with :ok <- require_owner(scope) do
      item |> Ecto.Changeset.change() |> Ecto.Changeset.force_change(:done, done) |> Repo.update()
    end
  end

  @doc "Takes an item off the list; `restore_checklist_item/2` puts it back as it was."
  @spec remove_checklist_item(Scope.t(), ChecklistItem.t(), DateTime.t()) ::
          {:ok, ChecklistItem.t()} | {:error, term()}
  def remove_checklist_item(%Scope{} = scope, %ChecklistItem{} = item, now \\ DateTime.utc_now()) do
    with :ok <- require_owner(scope) do
      changeset = Ecto.Changeset.change(item, removed_at: DateTime.truncate(now, :second))
      tracked(fn -> Repo.update(changeset) end, &record(scope, &1, "removed"))
    end
  end

  @doc """
  Puts a removed item back on the list, from the list or by undoing its
  removal in the history (its removal lines count as undone).
  """
  @spec restore_checklist_item(Scope.t(), ChecklistItem.t()) ::
          {:ok, ChecklistItem.t()} | {:error, term()}
  def restore_checklist_item(%Scope{} = scope, %ChecklistItem{} = item) do
    with :ok <- require_owner(scope) do
      # Read again under a lock, so a copy from a stale tab is not restored twice.
      Repo.transact(fn ->
        from(i in ChecklistItem, where: i.id == ^item.id, lock: "FOR UPDATE")
        |> Repo.one!()
        |> then(&put_back_checklist_item(scope, &1))
      end)
    end
  end

  # Already on the list (another tab, a second click): nothing to put back.
  defp put_back_checklist_item(_scope, %ChecklistItem{removed_at: nil} = item), do: {:ok, item}

  defp put_back_checklist_item(scope, item) do
    from(c in Change,
      where:
        c.trip_id == ^item.trip_id and c.item_type == "checklist_item" and c.item_id == ^item.id and
          c.action == "removed" and is_nil(c.undone_at)
    )
    |> Repo.update_all(set: [undone_at: DateTime.utc_now(:second)])

    with {:ok, item} <-
           item
           |> Ecto.Changeset.change()
           |> Ecto.Changeset.force_change(:removed_at, nil)
           |> Repo.update() do
      record(scope, item, "restored")
      {:ok, item}
    end
  end

  @doc """
  The trip's "before departure" list as the editor shows it, on today's date
  in the trip's time zone at `now`:

    * `items`: `{item, due, status}` for each item on the list, `due` from
      `ChecklistItem.due/2`; overdue items first, then those due within
      #{@soon_days} days, then the later ones, each by deadline; then those
      without a date (no deadline, departure undecided, day removed); done
      items last. `status` is `:overdue`, `:soon`, `:later`, `:undated` or
      `:done`;
    * `done`, `total`: how many of the items on the list are done;
    * `removed`: the items taken off the list, which can be restored;
    * `today`: the date the statuses were worked out for.

  Takes a trip from `get_trip/2`, which already checked the owner.
  """
  @spec checklist(Trip.t(), DateTime.t()) :: %{
          items: [{ChecklistItem.t(), term(), atom()}],
          done: non_neg_integer(),
          total: non_neg_integer(),
          removed: [ChecklistItem.t()],
          today: Date.t()
        }
  def checklist(%Trip{checklist_items: items} = trip, now \\ DateTime.utc_now()) do
    today = now |> DateTime.shift_zone!(trip.time_zone) |> DateTime.to_date()
    {removed, listed} = Enum.split_with(items, & &1.removed_at)

    rows =
      for item <- listed do
        due = ChecklistItem.due(item, trip)
        {item, due, checklist_status(item, due, today)}
      end

    %{
      items: Enum.sort_by(rows, &checklist_order/1),
      done: Enum.count(listed, & &1.done),
      total: length(listed),
      removed: removed,
      today: today
    }
  end

  defp checklist_status(%ChecklistItem{done: true}, _due, _today), do: :done

  defp checklist_status(_item, {_opens, due}, today) do
    case Date.diff(due, today) do
      days when days < 0 -> :overdue
      days when days <= @soon_days -> :soon
      _later -> :later
    end
  end

  defp checklist_status(_item, _due, _today), do: :undated

  @checklist_ranks %{overdue: 0, soon: 1, later: 2, undated: 3, done: 4}

  # Within a rank, by deadline; items without a date after those with one.
  defp checklist_order({item, {_opens, %Date{} = due}, status}),
    do: {@checklist_ranks[status], 0, Date.to_gregorian_days(due), item.id}

  defp checklist_order({item, _due, status}), do: {@checklist_ranks[status], 1, 0, item.id}

  # ── Roads (#122) ───────────────────────────────────────────────────────

  @doc """
  The reminder the day before a day: the trip day whose date is the day after
  `today` and how many of its roads will be older than the limit on that day
  (`Road.check_again?/3` on its date), or nil when there is no such day or
  nothing on it to check.
  """
  @spec road_reminder(Trip.t(), Date.t()) :: {Day.t(), pos_integer()} | nil
  # shortcut: shown on the trip page only, no push to the phone; revisit with #179
  def road_reminder(%Trip{departure_date: nil}, _today), do: nil

  def road_reminder(%Trip{days: days} = trip, today) do
    tomorrow = Date.add(today, 1)

    with %Day{} = day <- Enum.find(days, &(Trip.day_date(trip, &1.position) == tomorrow)),
         count when count > 0 <-
           Enum.count(day.roads, &Road.check_again?(&1, trip.road_check_days, tomorrow)) do
      {day, count}
    else
      _ -> nil
    end
  end

  # A day of another trip (a forged form) is refused, not stored.
  defp check_day(changeset) do
    trip_id = Ecto.Changeset.get_field(changeset, :trip_id)

    case Ecto.Changeset.get_change(changeset, :day_id) do
      nil ->
        changeset

      day_id ->
        if Repo.exists?(from d in Day, where: d.id == ^day_id and d.trip_id == ^trip_id),
          do: changeset,
          else:
            Ecto.Changeset.add_error(
              changeset,
              :day_id,
              dgettext_noop("errors", "is not a day of this trip")
            )
    end
  end

  # ── Today (#29) ────────────────────────────────────────────────────────

  @doc """
  The trip the owner's "Today" page is about, as `get_trip/2` gives it: the
  trip in progress, else the planned trip that departs first (one whose
  departure is undecided last), or nil. Owner only.
  """
  @spec current_trip(Scope.t()) :: Trip.t() | nil
  def current_trip(%Scope{} = scope) do
    trip =
      trip_in_progress() ||
        Repo.one(
          from t in Trip,
            where: t.state == "planned",
            order_by: [asc_nulls_last: t.departure_date, asc: t.id],
            limit: 1
        )

    trip && get_trip(scope, trip.id)
  end

  @doc """
  A day's checklist (ADR 0017), from `ChecklistItem.daily_templates/2`, with
  what the owner ticked on that day. An item with a measure also counts as
  done when `latest` (`Telemetry.latest_by_source/0`, given only for today)
  has a fresh reading (`Health.tile/3` at `now`) of its source whose field
  reaches the item's minimum:

    * `items`: `%{label, category, ticked, measure, done}`; `measure` is nil
      for an item without one, `:not_today` when `latest` is nil,
      `:no_reading` without a fresh number, or `{:met | :short, value}`;
    * `done`, `total`.
  """
  @spec daily_checklist(Trip.t(), Day.t(), map() | nil, DateTime.t()) :: %{
          items: [map()],
          done: non_neg_integer(),
          total: non_neg_integer()
        }
  def daily_checklist(%Trip{} = trip, %Day{id: day_id} = day, latest, now \\ DateTime.utc_now()) do
    ticked =
      from(i in ChecklistItem,
        where: i.day_id == ^day_id and i.applies_to != "before_departure" and i.done,
        select: i.label
      )
      |> Repo.all()
      |> MapSet.new()

    items =
      for template <- ChecklistItem.daily_templates(trip, day) do
        ticked? = MapSet.member?(ticked, template.label)
        measure = measure(template.measure, latest, now)

        template
        |> Map.take([:label, :category])
        |> Map.merge(%{
          ticked: ticked?,
          measure: measure,
          done: ticked? or match?({:met, _}, measure)
        })
      end

    %{items: items, done: Enum.count(items, & &1.done), total: length(items)}
  end

  defp measure(nil, _latest, _now), do: nil
  defp measure(_measure, nil, _now), do: :not_today

  defp measure({source, field, min}, latest, now) do
    case Health.tile(source, latest[source], now) do
      %{status: :fresh, reading: %{data: %{^field => value}}} when is_number(value) ->
        {if(value >= min, do: :met, else: :short), value}

      _ ->
        :no_reading
    end
  end

  @doc """
  Ticks (`done` true) or unticks an item of `day`'s checklist, named by its
  label. A label that is not on that day's list is refused. Takes the trip
  from `get_trip/2` and one of its days.
  """
  @spec tick_daily_item(Scope.t(), Trip.t(), Day.t(), String.t(), boolean()) ::
          {:ok, ChecklistItem.t()} | {:error, term()}
  def tick_daily_item(
        %Scope{} = scope,
        %Trip{id: trip_id} = trip,
        %Day{trip_id: trip_id} = day,
        label,
        done
      )
      when is_boolean(done) do
    with :ok <- require_owner(scope),
         %{} = template <-
           Enum.find(ChecklistItem.daily_templates(trip, day), &(&1.label == label)) ||
             {:error, :not_on_list} do
      %ChecklistItem{
        trip_id: trip_id,
        day_id: day.id,
        applies_to: template.applies_to,
        label: template.label,
        category: template.category,
        done: done
      }
      |> Ecto.Changeset.change()
      # The day or the trip removed meanwhile (another tab): an error, not a crash.
      |> Ecto.Changeset.foreign_key_constraint(:day_id)
      |> Ecto.Changeset.foreign_key_constraint(:trip_id)
      |> Repo.insert(
        on_conflict: [set: [done: done, updated_at: DateTime.utc_now(:second)]],
        conflict_target:
          {:unsafe_fragment, "(day_id, label) WHERE applies_to <> 'before_departure'"}
      )
    end
  end

  # ── Nearest help (#117) ────────────────────────────────────────────────

  # A phone position older than this no longer says where the car is.
  @recent_position_minutes 30
  @earth_radius_km 6371.0

  def recent_position_minutes, do: @recent_position_minutes

  @doc """
  The trip's contacts of `category` (every category when nil), nearest first,
  each with its straight-line distance in km: from the phone's latest position
  when it is at most #{@recent_position_minutes} minutes old at `now`, else
  from the closest of today's stops. Contacts without a place come after the
  placed ones, by city. `from` says what the distances are measured from:
  `{:phone, reading time}`, `:stops`, or nil when there is neither (then every
  contact is listed by city). Takes a trip from `get_trip/2`, which already
  checked the owner.
  """
  @spec nearest_help(Trip.t(), String.t() | nil, DateTime.t()) :: %{
          from: {:phone, DateTime.t()} | :stops | nil,
          contacts: [{Contact.t(), float() | nil}]
        }
  def nearest_help(%Trip{} = trip, category, now \\ DateTime.utc_now()) do
    {from, points} = help_origin(trip, now)

    measured =
      for contact <- trip.contacts,
          category in [nil, contact.category],
          do: {contact, distance_km(contact, points)}

    {placed, unplaced} = Enum.split_with(measured, fn {_contact, km} -> km end)

    %{
      from: from,
      contacts:
        Enum.sort_by(placed, fn {_contact, km} -> km end) ++
          Enum.sort_by(unplaced, fn {c, _km} -> {is_nil(c.city), c.city, c.name} end)
    }
  end

  # The phone's latest position if recent, else today's stops (the day on
  # today's date in the trip's zone, as the dashboard picks it).
  defp help_origin(trip, now) do
    case Telemetry.latest_by_source()["iphone"] do
      %{data: %{"lat" => lat, "lon" => lon}, ts: ts} when is_number(lat) and is_number(lon) ->
        if DateTime.diff(now, ts, :second) <= @recent_position_minutes * 60,
          do: {{:phone, ts}, [{lat, lon}]},
          else: stops_origin(trip, now)

      _ ->
        stops_origin(trip, now)
    end
  end

  defp stops_origin(trip, now) do
    date = now |> DateTime.shift_zone!(trip.time_zone) |> DateTime.to_date()
    day = day_on(trip, date)

    points =
      if day, do: for(leg <- day.legs, stop <- leg.stops, do: {stop.lat, stop.lon}), else: []

    if points == [], do: {nil, []}, else: {:stops, points}
  end

  defp distance_km(%Contact{lat: lat, lon: lon}, [_ | _] = points) when is_float(lat),
    do: points |> Enum.map(&haversine_km({lat, lon}, &1)) |> Enum.min()

  defp distance_km(_contact, _points), do: nil

  defp haversine_km({lat1, lon1}, {lat2, lon2}) do
    {phi1, phi2} = {radians(lat1), radians(lat2)}
    dphi = radians(lat2 - lat1)
    dlambda = radians(lon2 - lon1)

    a =
      :math.pow(:math.sin(dphi / 2), 2) +
        :math.cos(phi1) * :math.cos(phi2) * :math.pow(:math.sin(dlambda / 2), 2)

    2 * @earth_radius_km * :math.asin(min(1.0, :math.sqrt(a)))
  end

  defp radians(degrees), do: degrees * :math.pi() / 180

  # ── A night's stays and help (#204) ────────────────────────────────────

  # Around the town a day ends in: stays within 5 km and the supermarkets
  # within 1 km of each, and help within 10 km.
  @night_radii %{stay: 5_000, supermarket: 6_000, help: 10_000}
  @night_stays 20
  @night_market_km 1.0
  # As many as a candidate takes (`StayCandidate.changeset/2`).
  @night_markets 5
  @night_help 3
  # A found place is one already stored when one of the same kind and name lies
  # this close: OSM often maps a place twice, as a point and as an outline.
  @same_place_km 0.25

  @doc """
  The place a day ends at, the town its night is spent in (#204): its last
  stop, else its own stay. Nil when it has neither, or when the night is
  already an earlier day's stay of several nights (a rest day, even one with
  a day trip's stops). Takes a trip and its day from `get_trip/2`.
  """
  @spec night_place(Trip.t(), Day.t()) :: Stop.t() | Lodging.t() | nil
  def night_place(%Trip{days: days}, %Day{legs: legs, lodging: lodging, position: position}) do
    stayed? =
      Enum.any?(days, fn day ->
        day.lodging && day.position < position && position < day.position + day.lodging.nights
      end)

    unless stayed?, do: List.last(for(leg <- legs, stop <- leg.stops, do: stop)) || lodging
  end

  @doc """
  What OpenStreetMap has around a night's place (`night_place/2`), through
  `Overpass.night_places/2`; nothing is stored. `stays`: the nearest
  #{@night_stays} hotels, motels and guesthouses within
  #{div(@night_radii.stay, 1000)} km, each with the supermarkets within
  #{@night_market_km} km of it (#{@night_markets} at most, nearest first);
  `help`: the nearest #{@night_help} of each contact kind found within
  #{div(@night_radii.help, 1000)} km, kinds in `Contact.categories/0` order.
  Each place has `km`, its straight-line distance from the night's place; a
  place mapped twice nearby under one name comes once.
  """
  @spec look_up_night(%{lat: float(), lon: float()}) ::
          {:ok, %{stays: [map()], help: [map()]}} | {:error, :unavailable}
  def look_up_night(%{lat: lat, lon: lon}) do
    with {:ok, places} <- Overpass.night_places(%{lat: lat, lon: lon}, @night_radii) do
      by_kind =
        places
        |> Enum.map(&Map.put(&1, :km, haversine_km({lat, lon}, {&1.lat, &1.lon})))
        |> Enum.sort_by(& &1.km)
        # Compared only within one kind and name: a city can send thousands.
        |> Enum.group_by(&{&1.kind, String.downcase(&1.name)})
        |> Enum.flat_map(fn {_kind_name, same} -> Enum.reduce(same, [], &keep_once/2) end)
        |> Enum.sort_by(& &1.km)
        |> Enum.group_by(& &1.kind)

      stays =
        for stay <- Enum.take(by_kind["stay"] || [], @night_stays),
            do: Map.put(stay, :supermarkets, markets_near(stay, by_kind["supermarket"] || []))

      help =
        for kind <- Contact.categories(),
            place <- Enum.take(by_kind[kind] || [], @night_help),
            do: place

      {:ok, %{stays: stays, help: help}}
    end
  end

  # The nearest of a place mapped twice nearby under one name.
  defp keep_once(place, kept),
    do: if(Enum.any?(kept, &same_place?(&1, place)), do: kept, else: [place | kept])

  defp markets_near(stay, markets) do
    markets
    |> Enum.map(&{&1, haversine_km({stay.lat, stay.lon}, {&1.lat, &1.lon})})
    |> Enum.filter(fn {_market, km} -> km <= @night_market_km end)
    |> Enum.sort_by(fn {_market, km} -> km end)
    |> Enum.take(@night_markets)
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  Whether a place `look_up_night/1` found is stored already: a stay as the
  day's stay or one of its candidates, help as one of the trip's placed
  contacts of its kind, under the same name (case aside) within
  #{trunc(@same_place_km * 1000)} m. Takes a trip and a day from `get_trip/2`.
  """
  @spec found_on_trip?(Trip.t(), Day.t(), map()) :: boolean()
  def found_on_trip?(%Trip{} = trip, %Day{} = day, %{kind: kind} = place) do
    stored =
      if kind == "stay",
        do:
          for(stay <- [day.lodging | day.stay_candidates], stay, do: Map.put(stay, :kind, kind)),
        else: for(c <- trip.contacts, c.category == kind, do: Map.put(c, :kind, kind))

    Enum.any?(stored, &same_place?(&1, place))
  end

  defp same_place?(%{kind: kind, name: a, lat: lat, lon: lon}, %{kind: kind, name: b} = place)
       when is_float(lat) and is_float(lon),
       do:
         String.downcase(a) == String.downcase(b) and
           haversine_km({lat, lon}, {place.lat, place.lon}) <= @same_place_km

  defp same_place?(_stored, _place), do: false

  @doc """
  Stores the places of `look_up_night/1` the owner ticked for the night of
  the day `day_id`, all or nothing: each stay as a candidate of the day (as
  many nights as its stay, else one; its supermarkets; "accepts pets" when
  tagged so), each piece of help as a placed contact of its kind. Places
  already stored (`found_on_trip?/3`, the trip read again) are skipped, so a
  lookup run again adds nothing twice. Returns how many were added.
  """
  @spec add_found(Scope.t(), Trip.t(), integer(), [map()]) ::
          {:ok, non_neg_integer()} | {:error, :forbidden | :not_found | Ecto.Changeset.t()}
  def add_found(%Scope{} = scope, %Trip{id: trip_id}, day_id, places) do
    with :ok <- require_owner(scope) do
      Repo.transact(fn -> add_new_found(scope, get_trip(scope, trip_id), day_id, places) end)
    end
  end

  defp add_new_found(scope, %Trip{} = trip, day_id, places) do
    with %Day{} = day <- Enum.find(trip.days, &(&1.id == day_id)) || {:error, :not_found},
         {:ok, _trip, _day, n} <-
           Enum.reduce_while(places, {:ok, trip, day, 0}, &add_one_found(scope, &1, &2)),
         do: {:ok, n}
  end

  defp add_new_found(_scope, nil, _day_id, _places), do: {:error, :not_found}

  # Each one added counts as stored for the next, so one place twice is added once.
  defp add_one_found(scope, place, {:ok, trip, day, n} = acc) do
    cond do
      found_on_trip?(trip, day, place) ->
        {:cont, acc}

      place.kind == "stay" ->
        scope
        |> add_stay_candidate(day, found_stay(day, place))
        |> next_found(&{:ok, trip, %{day | stay_candidates: [&1 | day.stay_candidates]}, n + 1})

      true ->
        scope
        |> add_contact(trip, found_help(place))
        |> next_found(&{:ok, %{trip | contacts: [&1 | trip.contacts]}, day, n + 1})
    end
  end

  defp next_found({:ok, added}, next), do: {:cont, next.(added)}
  defp next_found(error, _next), do: {:halt, error}

  defp found_stay(day, place) do
    %{
      name: place.name,
      coordinates: Stop.coordinates_text(place),
      nights: (day.lodging && day.lodging.nights) || 1,
      phone: place.phone,
      pet_policy: if(place.pets, do: gettext("Accepts pets, as tagged on OpenStreetMap")),
      supermarkets:
        Enum.map(place.supermarkets, &%{name: &1.name, coordinates: Stop.coordinates_text(&1)})
    }
  end

  defp found_help(place) do
    %{
      name: place.name,
      category: place.kind,
      coordinates: Stop.coordinates_text(place),
      phone: place.phone,
      open_24h: place.open_24h
    }
  end

  # ── Day split (#119) ───────────────────────────────────────────────────

  # A place has a stay nearby when a candidate or a chosen stay of the trip
  # lies within this distance: a town's outskirts, a short drive away.
  @stay_radius_km 15

  def stay_radius_km, do: @stay_radius_km

  @doc "Saves the owner's limits for the day split."
  @spec update_split_limits(Scope.t(), Trip.t(), map()) ::
          {:ok, Trip.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def update_split_limits(%Scope{} = scope, %Trip{} = trip, attrs) do
    with :ok <- require_owner(scope),
         {:ok, limits} <-
           trip
           |> Trip.split_limits()
           |> SplitLimits.changeset(attrs)
           |> Ecto.Changeset.apply_action(:update) do
      changeset =
        trip
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_embed(:split_limits, limits)

      diff = Change.diff(Trip.split_limits(trip), limits)

      tracked(
        fn -> Repo.update(changeset) end,
        &record_edit(scope, &1, diff, type: "split_limits", label: nil)
      )
    end
  end

  @doc "Changeset for the day split's limits form."
  def change_split_limits(%Trip{} = trip, attrs \\ %{}),
    do: SplitLimits.changeset(Trip.split_limits(trip), attrs)

  @doc """
  Whether a stay candidate or a chosen stay of the trip (from `get_trip/2`)
  lies within #{@stay_radius_km} km of `place`.
  """
  @spec stay_nearby?(Trip.t(), map()) :: boolean()
  def stay_nearby?(%Trip{days: days}, %{lat: lat, lon: lon}) do
    Enum.any?(
      for(day <- days, stay <- [day.lodging | day.stay_candidates], stay, do: stay),
      &(haversine_km({lat, lon}, {&1.lat, &1.lon}) <= @stay_radius_km)
    )
  end

  @doc """
  The split of the trip's overnight places into days that `DaySplit` proposes
  under the trip's limits, for a trip from `get_trip/2`. Each proposed day
  takes the next day of the trip, skipping the rest days inside a stay of
  several nights, and new days after the last one; its date and zones are
  that day's.

  Each day carries what applying it writes (`legs`: one per stretch between
  two places, each with the two as its stops; `drive_start` and `drive_end`)
  and what happens to the day it lands on (`action`): `:new` (a day is
  added), `:fill` (an empty day: no legs and no driving hours), `:same` (it
  already has exactly that), `:sun` (driving starts at sunrise or dawn and it
  has those legs, but driving starts at another time: that of an earlier date
  or zone, or set by hand; #184) or `:shaped` (the owner shaped its legs or
  hours otherwise). `:sun` and `:shaped` days are kept unless the
  owner chooses to refresh or replace them. A day's title, notes, border mark,
  requirements, time zones, stay and candidates are never changed.

  Errors: `:too_few` places, `:no_date` (sun times need the departure
  date), `{:missing, [{from, to, :unknown | :no_road}]}` (stretches whose road
  is not known yet or was not found), `{:no_fit, from, to, position, reasons}`
  (no split keeps within the limits: the farthest place any split reaches,
  the next place, the day it would be, and the limits that day breaks).
  """
  @spec day_split(Trip.t()) ::
          {:ok, [map()]}
          | {:error,
             :too_few
             | :no_date
             | {:missing, [{OvernightPlace.t(), OvernightPlace.t(), :unknown | :no_road}]}
             | {:no_fit, OvernightPlace.t(), OvernightPlace.t(), pos_integer(),
                [DaySplit.reason()]}}
  def day_split(%Trip{overnight_places: places} = trip) do
    cond do
      length(places) < 2 -> {:error, :too_few}
      trip.departure_date == nil -> {:error, :no_date}
      true -> propose_split(trip, places)
    end
  end

  defp propose_split(trip, places) do
    inputs =
      for {place, previous} <- Enum.zip(places, [nil | places]) do
        %{
          lat: place.lat,
          lon: place.lon,
          must_stop: place.must_stop,
          stay: stay_nearby?(trip, place),
          drive: previous && OvernightPlace.drive(previous, place),
          detour: place.detour
        }
      end

    slots = split_slots(trip, length(places) - 1)
    places = List.to_tuple(places)
    sun? = Trip.split_limits(trip).start != "time"

    case DaySplit.propose(inputs, Trip.split_limits(trip), slots) do
      {:ok, days} ->
        {:ok, for({day, slot} <- Enum.zip(days, slots), do: split_day(day, slot, places, sun?))}

      {:error, {:missing, missing}} ->
        {:error,
         {:missing, for({i, why} <- missing, do: {elem(places, i - 1), elem(places, i), why})}}

      {:error, {:no_fit, from, to, number, reasons}} ->
        {:error,
         {:no_fit, elem(places, from), elem(places, to), Enum.at(slots, number - 1).position,
          reasons}}
    end
  end

  # The trip's days in order but the rest days inside a stay of several
  # nights (the car does not move), then new days after the last one.
  defp split_slots(%Trip{days: days} = trip, count) do
    resting =
      for %Day{lodging: %Lodging{nights: nights}} = day <- days,
          rest <- (day.position + 1)..(day.position + nights - 1)//1,
          into: MapSet.new(),
          do: rest

    last = days |> Enum.map(& &1.position) |> Enum.max(fn -> 0 end)

    existing = for day <- days, day.position not in resting, do: {day.position, day}
    # Enough new positions past the last day, skipping the rest days of a stay that
    # runs past it.
    added =
      (last + 1)..(last + count + MapSet.size(resting))//1
      |> Enum.reject(&(&1 in resting))
      |> Enum.map(&{&1, nil})

    for {position, day} <- Enum.take(existing ++ added, count) do
      {from, to} = Day.zones(day || %Day{}, trip)

      %{
        position: position,
        day: day,
        date: Trip.day_date(trip, position),
        from_zone: from,
        to_zone: to
      }
    end
  end

  defp split_day(day, slot, places, sun?) do
    stretch = for i <- day.from..day.to, do: elem(places, i)
    last = List.last(stretch)

    legs =
      for {[a, b], n} <- stretch |> Enum.chunk_every(2, 1, :discard) |> Enum.with_index(1) do
        %{
          # Trimmed as the leg's changeset trims it, so a written day reads as the same.
          name: "#{a.name} → #{b.name}" |> String.slice(0, 120) |> String.trim(),
          stops: [
            split_stop(a, if(n == 1, do: "start", else: "rest")),
            split_stop(b, if(b == last, do: "end", else: "rest"))
          ]
        }
      end

    drive_start = local_time(day.start, slot.from_zone)
    drive_end = local_time(day.arrival, slot.to_zone)

    Map.merge(day, %{
      position: slot.position,
      day: slot.day,
      date: slot.date,
      from_zone: slot.from_zone,
      to_zone: slot.to_zone,
      from: hd(stretch),
      to: last,
      through: stretch |> Enum.drop(1) |> Enum.drop(-1),
      legs: legs,
      drive_start: drive_start,
      drive_end: drive_end,
      action: split_action(slot.day, legs, {drive_start, drive_end}, sun?)
    })
  end

  defp split_stop(place, kind),
    do: %{name: place.name, kind: kind, lat: place.lat, lon: place.lon}

  # Whole minutes, as the day form's time fields take them.
  defp local_time(at, zone),
    do: %{
      (at
       |> DateTime.shift_zone!(zone)
       |> DateTime.to_time())
      | second: 0,
        microsecond: {0, 0}
    }

  defp split_action(nil, _legs, _hours, _sun?), do: :new

  defp split_action(%Day{legs: [], drive_start: nil, drive_end: nil}, _legs, _hours, _sun?),
    do: :fill

  defp split_action(%Day{} = day, legs, hours, sun?) do
    written =
      for leg <- day.legs,
          do: %{
            name: leg.name,
            stops: for(s <- leg.stops, do: %{name: s.name, kind: s.kind, lat: s.lat, lon: s.lon})
          }

    # Without the day's earlier date, a start that moved with the sun cannot be
    # told from one set by hand: either way, refreshing it is the owner's choice.
    cond do
      written != legs -> :shaped
      {day.drive_start, day.drive_end} == hours -> :same
      sun? and day.drive_start != elem(hours, 0) -> :sun
      true -> :shaped
    end
  end

  @doc """
  Applies a split the owner saw (`days`, from `day_split/1`), in one
  transaction: each `:new` day is added and each `:fill` day written with
  the split's legs, stops and driving hours, and so is each `:shaped` day
  when `replace?` (its legs are replaced); each `:sun` day gets the split's
  driving hours when `refresh_sun?` (its legs, their notes and roads stay);
  the other days are left as they are. Each leg a day loses gets a
  "replaced" history line with what it held, which `undo_change/2` puts back
  in its old place on the day, the split's legs staying (#188). Refused with `{:error, :changed}`, and
  nothing written, when the split worked out again from the stored trip is no
  longer the one seen. The new legs' roads come from `RouteLeg`, which finds
  them already known from the places'. Returns the number of days written.
  """
  @spec apply_day_split(Scope.t(), Trip.t(), [map()], boolean(), boolean()) ::
          {:ok, non_neg_integer()} | {:error, :forbidden | :changed | Ecto.Changeset.t()}
  def apply_day_split(%Scope{} = scope, %Trip{id: trip_id}, days, replace?, refresh_sun?) do
    with :ok <- require_owner(scope) do
      Repo.transact(fn ->
        apply_fresh_split(scope, trip_id, days, {replace?, refresh_sun?})
      end)
    end
  end

  defp apply_fresh_split(scope, trip_id, days, choices) do
    # Two applies of the same trip one after the other, never interleaved.
    Repo.one!(from t in Trip, where: t.id == ^trip_id, lock: "FOR UPDATE")
    trip = get_trip(scope, trip_id)

    with {:ok, fresh} <- day_split(trip),
         true <- split_signature(fresh) == split_signature(days),
         {:ok, written} <- write_split(scope, trip, fresh, choices) do
      # One line for the whole split: its legs are the split's, not edits.
      if written > 0,
        do:
          record(scope, trip, "applied",
            type: "day_split",
            label: nil,
            diff: %{"days" => written}
          )

      {:ok, written}
    else
      {:error, %Ecto.Changeset{}} = error -> error
      _ -> {:error, :changed}
    end
  end

  defp split_signature(days),
    do:
      for(
        d <- days,
        do: {d.position, d.day && d.day.id, d.action, d.legs, d.drive_start, d.drive_end}
      )

  defp write_split(scope, trip, days, {replace?, refresh_sun?}) do
    days
    |> Enum.filter(
      &(&1.action in [:new, :fill] or (&1.action == :shaped and replace?) or
          (&1.action == :sun and refresh_sun?))
    )
    |> Enum.reduce_while({:ok, 0}, fn split, {:ok, count} ->
      case write_split_day(scope, trip, split) do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        error -> {:halt, error}
      end
    end)
  end

  # Only the hours moved with the sun: the legs, their notes and roads stay.
  defp write_split_day(_scope, trip, %{action: :sun} = split) do
    split.day
    |> Day.changeset(%{drive_start: split.drive_start, drive_end: split.drive_end})
    |> Day.validate_driving_hours(trip)
    |> Repo.update()
  end

  defp write_split_day(scope, trip, split) do
    hours = %{drive_start: split.drive_start, drive_end: split.drive_end}

    day_result =
      case split.day do
        nil ->
          add_rest_days(trip, split.position)

          %Day{trip_id: trip.id, position: split.position}
          |> Day.changeset(hours)
          |> Day.validate_driving_hours(trip)
          |> Repo.insert()

        %Day{} = day ->
          # Each replaced leg keeps its line and snapshot, as a removal does.
          for leg <- Repo.all(from l in Leg, where: l.day_id == ^day.id, order_by: l.position),
              do: record(scope, leg, "replaced", snapshot: snapshot(leg))

          Repo.delete_all(from l in Leg, where: l.day_id == ^day.id)
          day |> Day.changeset(hours) |> Day.validate_driving_hours(trip) |> Repo.update()
      end

    with {:ok, day} <- day_result do
      split.legs
      |> Enum.with_index(1)
      |> Enum.reduce_while({:ok, day}, &insert_split_leg/2)
    end
  end

  # The rest days of a stay that runs past the trip's last day come before
  # the next new day, empty: day numbers have no gaps.
  defp add_rest_days(trip, position) do
    last =
      Repo.one(from d in Day, where: d.trip_id == ^trip.id, select: max(d.position)) || 0

    for rest <- (last + 1)..(position - 1)//1,
        do: Repo.insert!(%Day{trip_id: trip.id, position: rest})
  end

  defp insert_split_leg({leg, position}, {:ok, day} = ok) do
    with {:ok, inserted} <-
           %Leg{day_id: day.id, position: position}
           |> Leg.changeset(%{name: leg.name})
           |> Repo.insert(),
         {:ok, _stops} <- insert_split_stops(inserted, leg.stops) do
      route_later(inserted.id)
      {:cont, ok}
    else
      error -> {:halt, error}
    end
  end

  defp insert_split_stops(leg, stops) do
    stops
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {stop, n}, {:ok, acc} ->
      %Stop{leg_id: leg.id, position: n}
      |> Stop.changeset(%{
        name: stop.name,
        kind: stop.kind,
        coordinates: Stop.coordinates_text(stop)
      })
      |> Repo.insert()
      |> case do
        {:ok, inserted} -> {:cont, {:ok, [inserted | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  # ── A planned trip (#203) ──────────────────────────────────────────────

  @doc """
  Stores a trip the planner proposed (`Overlander.Trips.Planner.propose/6`),
  all or nothing, through the same functions as the editor, so its history
  says how it was built: the trip (name, departure, zone), its split limits,
  its overnight places in order, each with its stretch of the planned road
  (which the legs' roads are then found from, `RouteLeg`), and the split
  `days` the owner saw, applied by `apply_day_split/5` (refused with
  `{:error, :changed}` when the stored places would split otherwise).
  """
  @spec create_planned_trip(Scope.t(), Trip.t(), [map()]) ::
          {:ok, Trip.t()} | {:error, :forbidden | :changed | Ecto.Changeset.t()}
  def create_planned_trip(%Scope{} = scope, %Trip{} = planned, days) do
    attrs = Map.take(planned, [:name, :departure_date, :departure_time, :time_zone])
    limits = planned |> Trip.split_limits() |> Map.from_struct()

    Repo.transact(fn ->
      with {:ok, trip} <- create_trip(scope, attrs),
           {:ok, trip} <- update_split_limits(scope, trip, limits),
           :ok <- add_planned_places(scope, trip, planned.overnight_places),
           {:ok, _days} <- apply_day_split(scope, get_trip(scope, trip.id), days, false, false) do
        {:ok, trip}
      end
    end)
  end

  defp add_planned_places(scope, trip, places) do
    Enum.reduce_while(places, :ok, fn place, :ok ->
      attrs = %{
        name: place.name,
        coordinates: Stop.coordinates_text(place),
        must_stop: place.must_stop
      }

      with {:ok, added} <- add_overnight_place(scope, trip, attrs),
           # The road is the planner's: stored as `RouteLeg` stores one it found.
           {1, _} <-
             Repo.update_all(from(p in OvernightPlace, where: p.id == ^added.id),
               set: [
                 route: place.route,
                 route_key: place.route_key,
                 route_metres: place.route_metres,
                 route_seconds: place.route_seconds
               ]
             ) do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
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
        "road_check_days" => trip.road_check_days,
        "holidays_checked_on" =>
          trip.holidays_checked_on && Date.to_iso8601(trip.holidays_checked_on),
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
              "time_zone" => day.time_zone,
              "end_time_zone" => day.end_time_zone,
              "leaving_country" => day.leaving_country,
              "entering_country" => day.entering_country,
              "lodging" => export_lodging(day.lodging),
              "roads" => export_roads(day.roads),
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
        "contacts" => Enum.map(trip.contacts, &export_contact/1),
        "travellers" => Enum.map(trip.travellers, &export_traveller/1),
        "documents" => Enum.map(trip.documents, &export_document/1),
        "requirements" => export_requirements(trip.days),
        "holidays" => Enum.map(trip.holidays, &export_holiday/1),
        "checklist_templates" => export_checklist(trip)
      }
    }
  end

  # Unplaced and not open 24 h: left out, as in a 0.5.0 file.
  defp export_contact(%Contact{} = contact) do
    compact(%{
      "name" => contact.name,
      "category" => contact.category,
      "country" => contact.country,
      "city" => contact.city,
      "phone" => contact.phone,
      "notes" => contact.notes,
      "location" => contact.lat && %{"lat" => contact.lat, "lon" => contact.lon},
      "open_24h" => contact.open_24h || nil
    })
  end

  defp export_holiday(%Holiday{} = holiday) do
    compact(%{
      "country" => holiday.country,
      "kind" => holiday.kind,
      "name" => holiday.name,
      "starts_on" => Date.to_iso8601(holiday.starts_on),
      "ends_on" => holiday.ends_on && Date.to_iso8601(holiday.ends_on)
    })
  end

  defp export_traveller(%Traveller{} = traveller),
    do: %{"type" => traveller.type, "name" => traveller.name}

  defp export_document(%Document{} = document) do
    compact(%{
      "owner" => document.owner,
      "owner_name" => document.owner_name,
      "kind" => document.kind,
      "valid_until" => document.valid_until && Date.to_iso8601(document.valid_until),
      "physical_location" => document.physical_location
    })
  end

  defp export_requirements(days) do
    for day <- days, requirement <- day.requirements do
      %{"day" => day.position, "document_kind" => requirement.document_kind}
    end
  end

  # The one list the server stores (ADR 0015); its name is not stored.
  defp export_checklist(%Trip{checklist_items: items, days: days}) do
    case for(item <- items, is_nil(item.removed_at), do: export_checklist_item(item, days)) do
      [] ->
        []

      exported ->
        [%{"name" => "Before departure", "applies_to" => "before_departure", "items" => exported}]
    end
  end

  defp export_checklist_item(%ChecklistItem{} = item, days) do
    compact(%{
      "label" => item.label,
      "category" => item.category,
      "deadline" => export_deadline(item, days),
      "done" => item.done || nil
    })
  end

  defp export_deadline(%ChecklistItem{deadline: "date"} = item, _days) do
    deadline_window(
      %{"date" => Date.to_iso8601(item.date)},
      item.from_date && %{"date" => Date.to_iso8601(item.from_date)}
    )
  end

  defp export_deadline(%ChecklistItem{deadline: "departure"} = item, _days) do
    deadline_window(
      %{"days_before" => item.days_before},
      item.from_days_before && %{"days_before" => item.from_days_before}
    )
  end

  # An item whose day was removed has nothing left to count from: it goes
  # without a deadline.
  defp export_deadline(%ChecklistItem{deadline: "day", day_id: day_id} = item, days) do
    with %Day{position: position} <- Enum.find(days, &(&1.id == day_id)) do
      deadline_window(
        %{"days_before" => item.days_before, "day" => position},
        item.from_days_before && %{"days_before" => item.from_days_before, "day" => position}
      )
    end
  end

  defp export_deadline(%ChecklistItem{deadline: nil}, _days), do: nil

  defp deadline_window(until, from), do: compact(%{"until" => until, "from" => from})

  defp time_text(nil), do: nil
  defp time_text(%Time{} = time), do: Time.to_iso8601(time)

  # A day without roads leaves them out, as in a 0.7.0 file.
  defp export_roads([]), do: nil

  defp export_roads(roads) do
    for road <- roads do
      compact(%{
        "name" => road.name,
        "distance_km" => road.distance_km,
        "dual_carriageway_pct" => road.dual_carriageway_pct,
        "toll" => road.toll,
        "operator" => road.operator,
        "surface" => road.surface,
        "state" => road.state,
        "notes" => road.notes,
        "sources" => if(road.sources != [], do: road.sources),
        "checked_on" => road.checked_on && Date.to_iso8601(road.checked_on)
      })
    end
  end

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

  # Sections the schema plans but no screen stores yet (#24). Importing them
  # would drop them without a word, so a file that fills them is refused.
  @not_stored_yet ~w(alert_params)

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
         :ok <- check_stays(data["days"]),
         :ok <- check_requirements(data),
         :ok <- check_checklists(data) do
      case insert_trip(scope, data) do
        {:ok, trip} ->
          route_imported(trip)
          {:ok, get_trip(scope, trip.id)}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, changeset_problems(changeset)}

        {:error, problems} ->
          {:error, problems}
      end
    end
  end

  defp insert_trip(scope, data) do
    Repo.transact(fn ->
      with {:ok, trip} <- data |> trip_changeset() |> Repo.insert(),
           :ok <- insert_checklist(trip, data),
           :ok <- record(scope, trip, "imported"),
           do: {:ok, trip}
    end)
  end

  # The road is not in the file: each leg's is found again (or reused, when
  # the same stops are already known).
  defp route_imported(%Trip{days: days}),
    do: for(day <- days, leg <- day.legs, do: route_later(leg.id))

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

  # Only border days require documents. A document that expires before a day
  # that requires it is not refused here: the editor shows it, and an export
  # must import back as it was.
  defp check_requirements(data) do
    border_days = for %{"index" => i, "is_border_day" => true} <- data["days"], do: i

    case for {%{"day" => day}, i} <- Enum.with_index(data["requirements"] || []),
             day not in border_days,
             do: "#/trip/requirements/#{i}/day: day #{day} is not a border day" do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  # The "before departure" list is the only one stored yet (ADR 0015): one per
  # trip, no `auto_check`, and a deadline's window counts from the same thing
  # as its deadline (a date, the departure or the same day), opening no later.
  defp check_checklists(data) do
    templates = Enum.with_index(data["checklist_templates"] || [])

    first =
      Enum.find_value(templates, fn {t, i} -> t["applies_to"] == "before_departure" && i end)

    case for {template, t} <- templates,
             problem <-
               template_problems(
                 template,
                 "#/trip/checklist_templates/#{t}",
                 t == first,
                 data["days"]
               ),
             do: problem do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  defp template_problems(%{"applies_to" => "before_departure"} = template, path, true, days) do
    for {item, i} <- Enum.with_index(template["items"]),
        problem <- checklist_item_problems(item, "#{path}/items/#{i}", length(days)),
        do: problem
  end

  defp template_problems(%{"applies_to" => "before_departure"}, path, false, _days),
    do: ["#{path}: a trip has one before_departure list"]

  defp template_problems(_template, path, _first, _days),
    do: [
      "#{path}/applies_to: this server imports only the before_departure list; the daily lists come from its own templates"
    ]

  defp checklist_item_problems(item, path, day_count) do
    auto_check =
      if Map.has_key?(item, "auto_check"),
        do: [
          "#{path}/auto_check: this server does not import it; measured items come from its own templates"
        ],
        else: []

    auto_check ++ deadline_problems(item["deadline"], "#{path}/deadline", day_count)
  end

  defp deadline_problems(nil, _path, _day_count), do: []

  defp deadline_problems(%{"until" => until} = deadline, path, day_count) do
    from = deadline["from"]

    missing_day =
      for %{"day" => day} <- [until],
          day > day_count,
          do: "#{path}/until/day: there is no day #{day}"

    order =
      cond do
        from == nil ->
          []

        deadline_anchor(from) != deadline_anchor(until) ->
          [
            "#{path}/from: must count from the same as until (a date, the departure or the same day)"
          ]

        opens_after?(from, until) ->
          ["#{path}/from: is after until"]

        true ->
          []
      end

    missing_day ++ order
  end

  defp deadline_anchor(%{"date" => _}), do: :date
  defp deadline_anchor(%{"day" => day}), do: {:day, day}
  defp deadline_anchor(_point), do: :departure

  defp opens_after?(%{"date" => from}, %{"date" => until}),
    do: Date.compare(Date.from_iso8601!(from), Date.from_iso8601!(until)) == :gt

  defp opens_after?(%{"days_before" => from}, %{"days_before" => until}), do: from < until

  # After the trip, so a deadline that counts from a day gets its id.
  defp insert_checklist(%Trip{} = trip, data) do
    day_ids = Map.new(trip.days, &{&1.position, &1.id})

    problems =
      for {%{"applies_to" => "before_departure", "items" => items}, t} <-
            Enum.with_index(data["checklist_templates"] || []),
          {item, i} <- Enum.with_index(items),
          problem <-
            insert_checklist_item(
              trip,
              day_ids,
              item,
              "#/trip/checklist_templates/#{t}/items/#{i}"
            ),
          do: problem

    if problems == [], do: :ok, else: {:error, problems}
  end

  defp insert_checklist_item(trip, day_ids, item, path) do
    %ChecklistItem{
      trip_id: trip.id,
      day_id: day_ids[get_in(item, ["deadline", "until", "day"])],
      done: item["done"] == true
    }
    |> ChecklistItem.changeset(checklist_attrs(item))
    |> Repo.insert()
    |> case do
      {:ok, _} -> []
      {:error, changeset} -> changeset_problems(changeset, path)
    end
  end

  defp checklist_attrs(item) do
    deadline =
      case item["deadline"] do
        nil ->
          %{}

        %{"until" => %{"date" => date}} = d ->
          %{"deadline" => "date", "date" => date, "from_date" => get_in(d, ["from", "date"])}

        %{"until" => %{"days_before" => days} = until} = d ->
          %{
            "deadline" => if(until["day"], do: "day", else: "departure"),
            "days_before" => days,
            "from_days_before" => get_in(d, ["from", "days_before"])
          }
      end

    Map.merge(Map.take(item, ~w(label category)), deadline)
  end

  # One nested changeset, so Repo.insert/1 stores the whole tree in one
  # transaction and any invalid field leaves nothing behind.
  defp trip_changeset(data) do
    requirements = Enum.group_by(data["requirements"] || [], & &1["day"])

    changeset =
      Trip.changeset(
        %Trip{},
        Map.take(
          data,
          ~w(name departure_date departure_time time_zone road_check_days holidays_checked_on)
        )
      )

    trip = Ecto.Changeset.apply_changes(changeset)

    changeset
    |> Ecto.Changeset.put_assoc(
      :days,
      data["days"]
      |> positioned(&day_changeset(&1, Map.get(requirements, &1["index"], [])))
      |> Enum.map(&Day.validate_driving_hours(&1, trip))
    )
    |> Ecto.Changeset.put_assoc(
      :contacts,
      Enum.map(data["contacts"] || [], &contact_changeset/1)
    )
    |> Ecto.Changeset.put_assoc(
      :travellers,
      Enum.map(data["travellers"] || [], &Traveller.changeset(%Traveller{}, &1))
    )
    |> Ecto.Changeset.put_assoc(
      :documents,
      Enum.map(data["documents"] || [], &Document.changeset(%Document{}, &1))
    )
    |> Ecto.Changeset.put_assoc(
      :holidays,
      Enum.map(data["holidays"] || [], &Holiday.changeset(%Holiday{}, &1))
    )
  end

  defp day_changeset(day, requirements) do
    %Day{}
    |> Day.changeset(day)
    |> Ecto.Changeset.put_assoc(:legs, positioned(day["legs"], &leg_changeset/1))
    |> Ecto.Changeset.put_assoc(:lodging, day["lodging"] && lodging_changeset(day["lodging"]))
    |> Ecto.Changeset.put_assoc(
      :roads,
      positioned(day["roads"] || [], &Road.changeset(%Road{}, &1))
    )
    |> Ecto.Changeset.put_assoc(
      :requirements,
      Enum.map(requirements, &Requirement.changeset(%Requirement{}, &1))
    )
  end

  defp lodging_changeset(%{"location" => %{"lat" => lat, "lon" => lon}} = lodging),
    do: Lodging.changeset(%Lodging{lat: lat / 1, lon: lon / 1}, lodging)

  defp contact_changeset(%{"location" => %{"lat" => lat, "lon" => lon}} = contact),
    do: Contact.changeset(%Contact{lat: lat / 1, lon: lon / 1}, contact)

  defp contact_changeset(contact), do: Contact.changeset(%Contact{}, contact)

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

  defp changeset_problems(changeset, path \\ "#/trip") do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> flatten_errors(path)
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

  # ── History (#10) ──────────────────────────────────────────────────────

  @history_page 50

  def history_page, do: @history_page

  @doc """
  The trip's history, newest first: up to `limit` lines (#{@history_page}
  unless given) older than the line `before` (an id; nil for the newest),
  each with who made it. Owner only.
  """
  @spec list_changes(Scope.t(), Trip.t(), integer() | nil, pos_integer()) :: [Change.t()]
  def list_changes(%Scope{} = scope, %Trip{id: trip_id}, before \\ nil, limit \\ @history_page) do
    if Scope.owner?(scope) do
      query =
        from c in Change,
          where: c.trip_id == ^trip_id,
          order_by: [desc: c.id],
          limit: ^limit

      if(before, do: where(query, [c], c.id < ^before), else: query)
      |> Repo.all()
      |> Repo.preload(:user)
    else
      []
    end
  end

  @doc "A line of the trip's history with who made it, or nil when it is another trip's."
  @spec get_change(Trip.t(), integer()) :: Change.t() | nil
  def get_change(%Trip{id: trip_id}, id),
    do: Change |> Repo.get_by(id: id, trip_id: trip_id) |> Repo.preload(:user)

  @type undo_refusal ::
          :not_undoable
          | :already_undone
          | :parent_gone
          | :day_has_stay
          | {:overlaps, pos_integer()}
          | :not_border_day
          | :already_there
          | {:expires, pos_integer()}

  @doc """
  Undoes a removal (ADR 0021), or a leg a day split replaced (#188): the item
  comes back as it was, with what it held and its own ids, in its place among
  its siblings (renumbering them; the legs of the split that replaced a leg
  stay), and the line counts as undone; a new line says it was
  restored. All or nothing, refused with a reason when it cannot be put back
  cleanly:

    * `:not_undoable` (neither), `:already_undone`;
    * `:parent_gone`: the day, leg or trip it belonged to is gone (undo
      that removal first);
    * `:day_has_stay`, `{:overlaps, day}`: a stay would share its day, or a
      night with the stay that starts on `day`;
    * `:not_border_day`, `:already_there` (a required document kind or a
      traveller that is back already);
    * `{:expires, day}`: a document that expires before a border day that
      now requires it.
  """
  @spec undo_change(Scope.t(), Change.t()) ::
          {:ok, Change.t()} | {:error, :forbidden | undo_refusal()}
  def undo_change(%Scope{} = scope, %Change{id: id}) do
    with :ok <- require_owner(scope), do: Repo.transact(fn -> undo_locked(scope, id) end)
  end

  # The line is locked, so two undos of it cannot both put the item back.
  defp undo_locked(scope, id) do
    change = Repo.one!(from c in Change, where: c.id == ^id, lock: "FOR UPDATE")

    with :ok <- undoable(change),
         {:ok, item} <- put_back(scope, change),
         {:ok, change} <-
           change |> Ecto.Changeset.change(undone_at: DateTime.utc_now(:second)) |> Repo.update() do
      # A checklist item's own restore records its line.
      if change.item_type != "checklist_item", do: record(scope, item, "restored")
      {:ok, change}
    end
  end

  # A removal, and a leg a day split replaced: both keep what they took away.
  defp undoable(%Change{action: a, undone_at: nil}) when a in ~w(removed replaced), do: :ok
  defp undoable(%Change{action: a}) when a in ~w(removed replaced), do: {:error, :already_undone}
  defp undoable(_change), do: {:error, :not_undoable}

  # Its own function records the line and marks every removal line undone.
  defp put_back(scope, %Change{item_type: "checklist_item", item_id: id, trip_id: trip_id}) do
    case Repo.get_by(ChecklistItem, id: id, trip_id: trip_id) do
      %ChecklistItem{removed_at: %DateTime{}} = item -> put_back_checklist_item(scope, item)
      _ -> {:error, :already_undone}
    end
  end

  defp put_back(_scope, %Change{item_type: "day", snapshot: snapshot}) do
    day = Change.load("day", snapshot)

    with {:ok, day} <- put_back_positioned(day, :trip_id),
         :ok <- put_back_all(snapshot["stay_candidates"], "stay_candidate"),
         :ok <- put_back_day_stay(day, snapshot["lodging"]),
         :ok <- put_back_all(snapshot["requirements"], "requirement"),
         :ok <- put_back_all(snapshot["roads"], "road"),
         :ok <- put_back_all(snapshot["ticks"], "checklist_item"),
         :ok <- put_back_legs(snapshot["legs"]) do
      # Deadlines that counted from the day count from it again, unless the
      # owner gave them another day or another kind of deadline meanwhile.
      from(i in ChecklistItem,
        where:
          i.id in ^(snapshot["deadline_items"] || []) and i.trip_id == ^day.trip_id and
            is_nil(i.day_id) and i.deadline == "day"
      )
      |> Repo.update_all(set: [day_id: day.id])

      {:ok, day}
    end
  end

  defp put_back(_scope, %Change{item_type: "leg", snapshot: snapshot}) do
    with {:ok, leg} <- put_back_positioned(Change.load("leg", snapshot), :day_id),
         :ok <- put_back_all(snapshot["stops"], "stop") do
      route_later(leg.id)
      {:ok, leg}
    end
  end

  defp put_back(_scope, %Change{item_type: type, snapshot: snapshot})
       when type in ~w(stop road overnight_place) do
    item = Change.load(type, snapshot)
    {parent_field, _} = parent_of(item)

    with {:ok, item} <- put_back_positioned(item, parent_field) do
      reroute(item)
      {:ok, item}
    end
  end

  defp put_back(_scope, %Change{item_type: "lodging", snapshot: snapshot}) do
    stay = Change.load("lodging", snapshot)

    with %Day{} = day <- locked(Day, stay.day_id),
         :ok <- put_back_day_stay(day, snapshot) do
      {:ok, Repo.get!(Lodging, stay.id)}
    end
  end

  defp put_back(_scope, %Change{item_type: "requirement", snapshot: snapshot}) do
    requirement = Change.load("requirement", snapshot)

    case locked(Day, requirement.day_id) do
      %Day{is_border_day: true} -> insert_back(requirement, [:day_id, :document_kind])
      %Day{} -> {:error, :not_border_day}
      error -> error
    end
  end

  defp put_back(_scope, %Change{item_type: "traveller", snapshot: snapshot}),
    do: insert_back(Change.load("traveller", snapshot), [:trip_id, :type, :name])

  defp put_back(_scope, %Change{item_type: "document", snapshot: snapshot}) do
    document = Change.load("document", snapshot)

    case document |> Ecto.Changeset.change() |> check_expiry() do
      %Ecto.Changeset{valid?: true} -> Repo.insert(document)
      %{errors: [valid_until: {_message, opts}]} -> {:error, {:expires, opts[:day]}}
    end
  end

  defp put_back(_scope, %Change{item_type: "stay_candidate", snapshot: snapshot}) do
    candidate = Change.load("stay_candidate", snapshot)

    with %Day{} <- locked(Day, candidate.day_id), do: Repo.insert(candidate)
  end

  defp put_back(_scope, %Change{item_type: type, snapshot: snapshot})
       when type in ~w(contact holiday),
       do: Repo.insert(Change.load(type, snapshot))

  # In its own place among its siblings, under a parent still there (locked,
  # so it cannot go meanwhile).
  defp put_back_positioned(item, parent_field) do
    parent_id = Map.fetch!(item, parent_field)

    with %{} <- locked(parent_schema(parent_field), parent_id),
         {:ok, inserted} <- Repo.insert(item) do
      {:ok, _count} =
        renumber(
          Repo,
          item.__struct__,
          parent_field,
          parent_id,
          &place(&1, inserted.id, item.position)
        )

      {:ok, Repo.get!(item.__struct__, inserted.id)}
    end
  end

  defp locked(schema, id),
    do:
      Repo.one(from p in schema, where: p.id == ^id, lock: "FOR UPDATE") || {:error, :parent_gone}

  defp put_back_all(items, type) do
    Enum.each(items || [], &Repo.insert!(Change.load(type, &1)))
  end

  defp put_back_legs(legs) do
    for data <- legs || [] do
      leg = Repo.insert!(Change.load("leg", data))
      :ok = put_back_all(data["stops"], "stop")
      route_later(leg.id)
    end

    :ok
  end

  # On the day as it is now: no other stay on it, no night shared with
  # another. A candidate it was picked from that is gone no longer marks it.
  defp put_back_day_stay(_day, nil), do: :ok

  defp put_back_day_stay(%Day{} = day, data) do
    stay = Change.load("lodging", data)

    stay =
      if stay.stay_candidate_id && !Repo.get(StayCandidate, stay.stay_candidate_id),
        do: %{stay | stay_candidate_id: nil},
        else: stay

    cond do
      Repo.exists?(from l in Lodging, where: l.day_id == ^day.id) ->
        {:error, :day_has_stay}

      overlap = stay_overlap({day.position, stay.nights}, day.id, day.trip_id) ->
        {:error, {:overlaps, overlap}}

      true ->
        Repo.insert!(stay)
        :ok
    end
  end

  defp insert_back(item, unique) do
    item
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(unique)
    |> Repo.insert()
    |> case do
      {:ok, item} -> {:ok, item}
      {:error, _changeset} -> {:error, :already_there}
    end
  end

  # What a removal takes away: the item and, for a day or a leg, all it holds.
  defp snapshot(%Day{} = day) do
    day =
      Repo.preload(day, [:lodging, :requirements, :roads, :stay_candidates, legs: :stops],
        force: true
      )

    lists =
      from(i in ChecklistItem, where: i.day_id == ^day.id)
      |> Repo.all()
      |> Enum.group_by(&(&1.applies_to == "before_departure"))

    Map.merge(Change.dump(day), %{
      "legs" => Enum.map(day.legs, &snapshot/1),
      "lodging" => day.lodging && Change.dump(day.lodging),
      "requirements" => Enum.map(day.requirements, &Change.dump/1),
      "roads" => Enum.map(day.roads, &Change.dump/1),
      "stay_candidates" => Enum.map(day.stay_candidates, &Change.dump/1),
      # The day's checklist ticks go with it; the deadlines that count from it
      # stay on the list without a day.
      "ticks" => Enum.map(lists[false] || [], &Change.dump/1),
      "deadline_items" => Enum.map(lists[true] || [], & &1.id)
    })
  end

  defp snapshot(%Leg{} = leg) do
    leg = Repo.preload(leg, :stops, force: true)
    Map.put(Change.dump(leg), "stops", Enum.map(leg.stops, &Change.dump/1))
  end

  defp snapshot(item), do: Change.dump(item)

  # The write and its history line in one transaction: `line` gets what the
  # write gave and records it, so neither is ever stored without the other.
  defp tracked(write, line) do
    Repo.transact(fn ->
      with {:ok, result} <- write.() do
        line.(result)
        {:ok, result}
      end
    end)
  end

  defp added(scope), do: &record(scope, &1, "added")

  defp edited(scope, before), do: &record_edit(scope, &1, Change.diff(before, &1))

  # Only the fields that changed; saving a form unchanged writes no line.
  defp record_edit(scope, item, diff, opts \\ [])
  defp record_edit(_scope, _item, diff, _opts) when diff == %{}, do: :ok

  defp record_edit(scope, item, diff, opts),
    do: record(scope, item, "edited", [diff: diff] ++ opts)

  defp record(scope, item, action, opts \\ []) do
    {trip_id, day} = whereabouts(item)

    Repo.insert!(%Change{
      trip_id: trip_id,
      user_id: scope && scope.user && scope.user.id,
      item_type: opts[:type] || Change.type(item),
      item_id: item.id,
      label: Keyword.get_lazy(opts, :label, fn -> Change.label(item) end),
      day: day,
      action: action,
      diff: opts[:diff],
      snapshot: opts[:snapshot]
    })

    :ok
  end

  # The trip an item belongs to and the number of the day it is on, if any.
  defp whereabouts(%Trip{id: id}), do: {id, nil}
  defp whereabouts(%Day{trip_id: trip_id, position: position}), do: {trip_id, position}

  defp whereabouts(%ChecklistItem{trip_id: trip_id}), do: {trip_id, nil}

  defp whereabouts(%Stop{leg_id: leg_id}),
    do:
      Repo.one!(
        from l in Leg,
          join: d in assoc(l, :day),
          where: l.id == ^leg_id,
          select: {d.trip_id, d.position}
      )

  defp whereabouts(%{day_id: day_id}) when is_integer(day_id),
    do: Repo.one!(from d in Day, where: d.id == ^day_id, select: {d.trip_id, d.position})

  defp whereabouts(%{trip_id: trip_id}), do: {trip_id, nil}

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

  # A day's checklist ticks go with it; the database would only clear their day.
  defp delete_ticks(multi, %Day{id: id}) do
    Multi.delete_all(
      multi,
      :ticks,
      from(i in ChecklistItem, where: i.day_id == ^id and i.applies_to != "before_departure")
    )
  end

  defp delete_ticks(multi, _item), do: multi

  defp parent_schema(:trip_id), do: Trip
  defp parent_schema(:day_id), do: Day
  defp parent_schema(:leg_id), do: Leg

  defp parent_of(%Day{trip_id: id}), do: {:trip_id, id}
  defp parent_of(%Leg{day_id: id}), do: {:day_id, id}
  defp parent_of(%Stop{leg_id: id}), do: {:leg_id, id}
  defp parent_of(%OvernightPlace{trip_id: id}), do: {:trip_id, id}
  defp parent_of(%Road{day_id: id}), do: {:day_id, id}

  defp changeset_for(%Leg{} = leg, attrs), do: Leg.changeset(leg, attrs)
  defp changeset_for(%Contact{} = contact, attrs), do: change_contact(contact, attrs)
  defp changeset_for(%Road{} = road, attrs), do: Road.changeset(road, attrs)
  defp changeset_for(%Holiday{} = holiday, attrs), do: Holiday.changeset(holiday, attrs)

  defp changeset_for(%StayCandidate{} = candidate, attrs),
    do: change_stay_candidate(candidate, attrs)

  defp clamp(_position, 0), do: 1
  defp clamp(position, count), do: position |> max(1) |> min(count)

  # A stop added, edited, moved or deleted changes its leg's road. Saving never
  # waits for it: the job asks OSRM later.
  defp reroute(%Stop{leg_id: leg_id}), do: route_later(leg_id)

  # Any change to a place changes its stretch or a neighbour's: the job asks
  # only for those not known for the places as they are now.
  defp reroute(%OvernightPlace{trip_id: trip_id}) do
    %{trip_id: trip_id} |> RouteLeg.new() |> Oban.insert()
    :ok
  end

  defp reroute(_item), do: :ok

  defp route_later(leg_id) do
    %{leg_id: leg_id} |> RouteLeg.new() |> Oban.insert()
    :ok
  end

  defp require_owner(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})
end
