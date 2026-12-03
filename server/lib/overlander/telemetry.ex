defmodule Overlander.Telemetry do
  @moduledoc """
  Receives telemetry envelopes from the hub and the phone, stores them once,
  and tells live screens about each new reading.
  """

  import Ecto.Query

  require Logger

  alias Overlander.Contracts.Message
  alias Overlander.Repo
  alias Overlander.Telemetry.Reading

  @contract_version Message.version()
  @pubsub Overlander.PubSub
  @topic "telemetry:readings"

  @type ingest_result :: {:ok, :inserted | :duplicate, Reading.t() | nil} | {:error, term()}

  @doc "PubSub topic that receives `{:reading, %Reading{}}` for every new reading."
  def pubsub_topic, do: @topic

  @doc "Subscribes the caller to new readings."
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc """
  Stores an envelope sent by `device` (the device of the sender's ingest
  token). An envelope that names another device is refused.
  """
  @spec ingest_for(String.t(), term()) :: ingest_result()
  def ingest_for(device, envelope) do
    case envelope do
      %{"device" => ^device} -> ingest(envelope)
      _other -> {:error, {:not_from_device, device}}
    end
  end

  @doc """
  Validates an already-decoded envelope against the contract and stores it.
  A repeated `(device, stream, seq)` is accepted and reported as `:duplicate`.

  An envelope from a newer contract than this server knows gives
  `{:error, {:newer_contract, v}}`: it is not invalid, only early, and the
  sender should keep it until the server is updated.
  """
  @spec ingest(map()) :: ingest_result()
  def ingest(%{"v" => v}) when is_integer(v) and v > @contract_version,
    do: {:error, {:newer_contract, v}}

  def ingest(envelope) do
    with {:ok, envelope} <- Message.validate(envelope),
         {:ok, ts, _offset} <- DateTime.from_iso8601(envelope["ts"]) do
      envelope
      |> to_attrs(ts)
      |> insert_once()
    else
      {:error, reason} when is_atom(reason) -> {:error, {:bad_timestamp, reason}}
      {:error, details} -> {:error, {:invalid_envelope, details}}
    end
  end

  @doc """
  Most recent reading for each source, across all devices. With `until`, only
  readings taken at or before it count (a delayed reader's dashboard).
  """
  @spec latest_by_source(DateTime.t() | nil) :: %{String.t() => Reading.t()}
  def latest_by_source(until \\ nil) do
    from(r in Reading,
      distinct: r.source,
      order_by: [asc: r.source, desc: r.ts, desc: r.seq]
    )
    |> then(&if(until, do: where(&1, [r], r.ts <= ^until), else: &1))
    |> Repo.all()
    |> Map.new(&{&1.source, &1})
  end

  defp to_attrs(envelope, ts) do
    %{
      device: envelope["device"],
      stream: envelope["stream"],
      seq: envelope["seq"],
      source: envelope["source"],
      type: envelope["type"],
      ts: ts,
      data: envelope["data"],
      contract_version: envelope["v"]
    }
  end

  defp insert_once(attrs) do
    changeset = Reading.changeset(%Reading{}, attrs)

    case Repo.insert(changeset, on_conflict: :nothing, conflict_target: [:device, :stream, :seq]) do
      {:ok, %Reading{id: nil}} ->
        Logger.debug("telemetry duplicate #{attrs.device}/#{attrs.stream}/#{attrs.seq}")
        {:ok, :duplicate, nil}

      {:ok, reading} ->
        Phoenix.PubSub.broadcast(@pubsub, @topic, {:reading, reading})
        {:ok, :inserted, reading}

      {:error, changeset} ->
        {:error, {:invalid_envelope, changeset.errors}}
    end
  end
end
