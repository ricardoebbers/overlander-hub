defmodule Overlander.Health do
  @moduledoc """
  Turns the latest reading of each source into a tile: fresh, stale or never
  seen. A stale source is never shown as if its last value were current (PL-01).

  Each tile also gets a level for the status band, judged against the state
  the owner expects the car to be in (driving, parked, hotel):

    * `:green` - reporting.
    * `:yellow` - stale (`:late`).
    * `:red` - silent for 5 times its stale limit (`:stopped`).
    * `:grey` - off on purpose in the expected state (`:off`), or never seen
      (`:no_data`).

  A car source that is yellow or red while the car hub is silent too gets the
  reason `:hub_silent`, so the board points at the hub first. `judge/2` and
  `band/1` are pure, so alerts can reuse them.

  The owner can ask the car hub to restart its own process behind a yellow or
  red tile (`request_restart/3`, ADR 0023): the source's reader, or for the hub
  tile the uplink its heartbeat travels through. The request goes as a
  `{:restart, request}` message to the hub's channel processes, which join
  `Overlander.HubChannels` under their device (`register_hub_channel/1`);
  the hub's reply comes back through `record_restart_reply/3`. Each request is
  kept with who asked and the reply, and `restart_outcome/2` says whether the
  source came back within a minute by the same freshness as the tiles.
  """

  import Ecto.Query

  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Message
  alias Overlander.Contracts.Restart
  alias Overlander.Health.RestartRequest
  alias Overlander.Repo
  alias Overlander.Telemetry
  alias Overlander.Telemetry.Reading

  defmodule Tile do
    @moduledoc "Health of one source at a point in time."
    @enforce_keys [:source, :status]
    defstruct [:source, :status, :age_seconds, :reading, :headline, :level, :reason]

    @type status :: :fresh | :stale | :never
    @type level :: :green | :yellow | :red | :grey
    @type reason :: :late | :stopped | :hub_silent | :off | :no_data | nil
    @type t :: %__MODULE__{
            source: String.t(),
            status: status(),
            age_seconds: non_neg_integer() | nil,
            reading: Overlander.Telemetry.Reading.t() | nil,
            headline: String.t() | nil,
            level: level() | nil,
            reason: reason()
          }
  end

  # Sources the server itself does not report on as a tile.
  @not_tiles ["server"]

  # Every other source reaches the server through the car hub.
  @not_via_hub ["hub", "iphone"]

  # A stale source turns red once it has been silent this many times its
  # stale limit (`stale_after/1`).
  @stopped_after_stale_periods 5

  # Sources that are off on purpose in each expected state: grey, not red.
  # shortcut: guessed without the hardware, revisit after real nights parked and at a lodging (#81)
  @off_when %{
    "driving" => [],
    "parked" => ["obd", "dashcam"],
    "hotel" => ["hub", "obd", "imu", "dashcam", "im4c", "starlink", "bluetti"]
  }
  @expected_states ["driving", "parked", "hotel"]

  # A restart is asked at most once a minute per hub process, and a source
  # that sends a fresh reading within that minute came back.
  @restart_window_seconds 60
  @restarts_topic "health:restarts"
  @hub_channels Overlander.HubChannels

  # First key found wins; it is the one number a person glances at.
  @headline_keys %{
    "hub" => [{"queue_depth", "fila"}],
    "starlink" => [{"latency_ms", "ms"}],
    "bluetti" => [{"soc_pct", "%"}],
    "obd" => [{"speed_kmh", "km/h"}],
    "imu" => [{"az", "g"}],
    "iphone" => [{"battery_pct", "%"}]
  }

  @doc "Sources that get a tile, in contract order."
  @spec tile_sources() :: [String.t()]
  def tile_sources, do: Message.sources() -- @not_tiles

  @doc "States the owner can say the car is in."
  @spec expected_states() :: [String.t()]
  def expected_states, do: @expected_states

  @doc "One tile per source, built from the stored readings and judged against `expected`."
  @spec snapshot(String.t(), DateTime.t()) :: [Tile.t()]
  def snapshot(expected \\ "driving", now \\ DateTime.utc_now()) do
    latest = Telemetry.latest_by_source()

    tile_sources()
    |> Enum.map(&tile(&1, Map.get(latest, &1), now))
    |> judge(expected)
  end

  @doc "Tile for one source given its latest reading (or nil)."
  @spec tile(String.t(), Reading.t() | nil, DateTime.t()) :: Tile.t()
  def tile(source, nil, _now), do: %Tile{source: source, status: :never}

  def tile(source, %Reading{} = reading, now) do
    age = max(DateTime.diff(now, reading.ts, :second), 0)
    fresh? = age <= stale_after(source)

    %Tile{
      source: source,
      status: if(fresh?, do: :fresh, else: :stale),
      age_seconds: age,
      reading: reading,
      headline: if(fresh?, do: headline(source, reading.data), else: nil)
    }
  end

  @doc "Sets each tile's level and reason for the `expected` state."
  @spec judge([Tile.t()], String.t()) :: [Tile.t()]
  def judge(tiles, expected) do
    off = Map.fetch!(@off_when, expected)
    hub = Enum.find(tiles, &(&1.source == "hub"))
    hub_silent? = hub != nil and hub.status == :stale and "hub" not in off

    Enum.map(tiles, fn tile ->
      {level, reason} = assess(tile, tile.source in off, hub_silent?)
      %{tile | level: level, reason: reason}
    end)
  end

  defp assess(_tile, true = _off?, _hub_silent?), do: {:grey, :off}
  defp assess(%Tile{status: :never}, _off?, _hub_silent?), do: {:grey, :no_data}
  defp assess(%Tile{status: :fresh}, _off?, _hub_silent?), do: {:green, nil}

  defp assess(%Tile{source: source, age_seconds: age}, _off?, hub_silent?) do
    level = if age > @stopped_after_stale_periods * stale_after(source), do: :red, else: :yellow

    cond do
      hub_silent? and source not in @not_via_hub -> {level, :hub_silent}
      level == :red -> {:red, :stopped}
      true -> {:yellow, :late}
    end
  end

  @doc "The band's level: the worst tile level; grey when every tile is grey."
  @spec band([Tile.t()]) :: Tile.level()
  def band(tiles) do
    levels = Enum.map(tiles, & &1.level)
    Enum.find([:red, :yellow, :green], :grey, &(&1 in levels))
  end

  @doc "The state the owner last said the car is in; driving until they say otherwise."
  @spec expected_state() :: String.t()
  def expected_state do
    from(e in "health_expected_states", order_by: [desc: e.id], limit: 1, select: e.state)
    |> Repo.one() || "driving"
  end

  @doc "The owner says which state the car is in."
  @spec set_expected_state(Scope.t(), String.t()) :: :ok | {:error, :forbidden | :invalid}
  def set_expected_state(%Scope{} = scope, state) when state in @expected_states do
    if Scope.owner?(scope) do
      {1, _} =
        Repo.insert_all("health_expected_states", [
          %{state: state, inserted_at: DateTime.utc_now()}
        ])

      :ok
    else
      {:error, :forbidden}
    end
  end

  def set_expected_state(%Scope{}, _state), do: {:error, :invalid}

  @doc "Seconds a source may stay silent before it counts as stale."
  @spec stale_after(String.t()) :: pos_integer()
  def stale_after(source) do
    :overlander
    |> Application.get_env(:health_stale_after_seconds, %{})
    |> Map.get(source, 60)
  end

  defp headline(source, data) do
    @headline_keys
    |> Map.get(source, [])
    |> Enum.find_value(fn {key, unit} ->
      case Map.get(data, key) do
        value when is_number(value) -> "#{format_number(value)} #{unit}"
        _ -> nil
      end
    end)
  end

  defp format_number(value) when is_integer(value), do: Integer.to_string(value)
  defp format_number(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 1)

  # Restarting a hub process (ADR 0023) ------------------------------------

  @doc """
  The hub process behind a tile: the source's runner, or the uplink for the
  hub's own tile (its heartbeat travels through it). `nil` for a source that
  does not come through the hub.
  """
  @spec restart_target(String.t()) :: String.t() | nil
  def restart_target("hub"), do: "uplink"

  def restart_target(source) do
    if source in tile_sources() and source not in @not_via_hub, do: source
  end

  @doc "Whether a tile gets a restart button: a hub source that is yellow or red."
  @spec restartable?(Tile.t()) :: boolean()
  def restartable?(%Tile{level: level, reading: reading, source: source}),
    do: level in [:yellow, :red] and reading != nil and restart_target(source) != nil

  @doc "Called by a hub's channel process when it joins, so requests can reach it."
  @spec register_hub_channel(String.t()) :: :ok
  def register_hub_channel(device) do
    {:ok, _owner} = Registry.register(@hub_channels, device, System.monotonic_time())
    :ok
  end

  @doc "Subscribes the caller to `:restarts_changed`, sent when a request is made or answered."
  def subscribe_restarts, do: Phoenix.PubSub.subscribe(Overlander.PubSub, @restarts_topic)

  @doc """
  The owner asks the car hub to restart the process behind `source`'s tile.
  Only a yellow or red hub source can be restarted, at most once a minute,
  and only while its hub is connected; the request is stored before it is
  sent.
  """
  @spec request_restart(Scope.t(), String.t(), DateTime.t()) ::
          {:ok, RestartRequest.t()}
          | {:error, :forbidden | :not_restartable | :too_soon | :not_connected}
  def request_restart(%Scope{} = scope, source, now \\ DateTime.utc_now()) do
    with :ok <- owner(scope),
         {:ok, tile} <- restartable_tile(source, now),
         device = tile.reading.device,
         target = restart_target(source),
         {:ok, channel} <- hub_channel(device),
         {:ok, request} <- insert_restart(scope, device, source, target, now) do
      {:ok, payload} = Restart.request(request.id, target)
      send(channel, {:restart, payload})
      broadcast_restarts()
      {:ok, request}
    end
  end

  # Check and insert under a lock per device and target, so two tabs clicking
  # in the same instant send one restart; the hub gets it after the commit.
  defp insert_restart(scope, device, source, target, now) do
    since = DateTime.add(now, -@restart_window_seconds)

    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [
        "hub_restart:#{device}:#{target}"
      ])

      asked? =
        Repo.exists?(
          from r in RestartRequest,
            where: r.device == ^device and r.target == ^target and r.inserted_at > ^since
        )

      if asked? do
        {:error, :too_soon}
      else
        {:ok,
         Repo.insert!(%RestartRequest{
           id: Ecto.UUID.generate(),
           device: device,
           source: source,
           target: target,
           user_id: scope.user.id,
           inserted_at: now
         })}
      end
    end)
  end

  defp owner(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})

  defp restartable_tile(source, now) do
    case Enum.find(snapshot(expected_state(), now), &(&1.source == source)) do
      %Tile{} = tile -> if restartable?(tile), do: {:ok, tile}, else: {:error, :not_restartable}
      nil -> {:error, :not_restartable}
    end
  end

  # The channel that joined last: after a reconnect the old one can linger
  # until its socket times out, and the hub must get the request once.
  defp hub_channel(device) do
    case Registry.lookup(@hub_channels, device) do
      [] -> {:error, :not_connected}
      channels -> {:ok, channels |> Enum.max_by(fn {_pid, joined} -> joined end) |> elem(0)}
    end
  end

  @doc """
  Stores the hub's reply to a request it was sent. The reply must keep to
  `contracts/restart-reply.schema.json` and answer a request for `device`
  (the sender's) that has no reply yet.
  """
  @spec record_restart_reply(String.t(), term(), DateTime.t()) ::
          :ok | {:error, :unknown_request | {:invalid_reply, map()}}
  def record_restart_reply(device, reply, now \\ DateTime.utc_now()) do
    with :ok <- valid_reply(reply),
         {1, _} <-
           Repo.update_all(
             from(r in RestartRequest,
               where: r.id == ^reply["id"] and r.device == ^device and is_nil(r.result)
             ),
             set: [result: reply["result"], replied_at: now]
           ) do
      broadcast_restarts()
      :ok
    else
      {0, _} -> {:error, :unknown_request}
      {:error, _} = error -> error
    end
  end

  defp valid_reply(reply) do
    case Restart.validate_reply(reply) do
      :ok -> :ok
      {:error, details} -> {:error, {:invalid_reply, details}}
    end
  end

  defp broadcast_restarts,
    do: Phoenix.PubSub.broadcast(Overlander.PubSub, @restarts_topic, :restarts_changed)

  @typedoc """
  `:asked` (no reply yet), `:no_answer` (none within the minute), `:restarted`
  (waiting for a fresh reading), `:back` (one came within the minute),
  `:not_back` (none did), `:unknown_source` or `:refused` (the hub did nothing).
  """
  @type restart_outcome ::
          :asked | :no_answer | :restarted | :back | :not_back | :unknown_source | :refused

  @doc """
  Restart requests made after `since`, and at least the five latest, newest
  first, with who asked and each one's outcome at `now`.
  """
  @spec restart_requests(DateTime.t(), DateTime.t()) :: [
          {RestartRequest.t(), restart_outcome()}
        ]
  def restart_requests(since, now \\ DateTime.utc_now()) do
    latest = from(r in RestartRequest, order_by: [desc: r.inserted_at], limit: 5, select: r.id)

    from(r in RestartRequest,
      where: r.inserted_at > ^since or r.id in subquery(latest),
      order_by: [desc: r.inserted_at],
      preload: :user
    )
    |> Repo.all()
    |> Enum.map(&{&1, restart_outcome(&1, now)})
  end

  @doc """
  Where a request stands at `now`. A source came back when one of its
  readings reached the server within the minute after the request and was
  fresh on arrival, by the tile's own limit (`stale_after/1`). Arrival is the
  server's clock, so a hub clock that is off only matters as it does for the
  tiles.
  """
  @spec restart_outcome(RestartRequest.t(), DateTime.t()) :: restart_outcome()
  def restart_outcome(%RestartRequest{} = request, now) do
    deadline = DateTime.add(request.inserted_at, @restart_window_seconds)
    over? = DateTime.after?(now, deadline)

    case request.result do
      nil -> if over?, do: :no_answer, else: :asked
      "unknown_source" -> :unknown_source
      "refused" -> :refused
      "ok" -> if came_back?(request, deadline), do: :back, else: ok_outcome(over?)
    end
  end

  defp ok_outcome(true = _over?), do: :not_back
  defp ok_outcome(false), do: :restarted

  # Fresh on arrival is `tile/3`'s rule (age at most `stale_after/1`), in SQL.
  # The bound on ts follows from it and lets the (source, ts) index find them.
  defp came_back?(request, deadline) do
    stale = stale_after(request.source)

    Repo.exists?(
      from r in Reading,
        where:
          r.source == ^request.source and r.device == ^request.device and
            r.ts >= ^DateTime.add(request.inserted_at, -stale) and
            r.received_at >= ^request.inserted_at and r.received_at <= ^deadline and
            r.ts >= datetime_add(r.received_at, ^(-stale), "second")
    )
  end
end
