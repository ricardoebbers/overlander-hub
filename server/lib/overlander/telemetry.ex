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

  @pubsub Overlander.PubSub
  @topic "telemetry:readings"
  @topic_prefix ["overlander", "v1"]

  @type ingest_result :: {:ok, :inserted | :duplicate, Reading.t() | nil} | {:error, term()}

  @doc "PubSub topic that receives `{:reading, %Reading{}}` for every new reading."
  def pubsub_topic, do: @topic

  @doc "Subscribes the caller to new readings."
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc """
  Handles one MQTT message. The topic must be `overlander/v1/<device>/<source>`
  and agree with the envelope inside the payload.
  """
  @spec ingest_mqtt(String.t() | [String.t()], binary()) :: ingest_result()
  def ingest_mqtt(topic, payload) when is_binary(topic),
    do: ingest_mqtt(String.split(topic, "/"), payload)

  def ingest_mqtt(@topic_prefix ++ [device, source], payload) when is_binary(payload) do
    with {:ok, envelope} <- decode(payload),
         :ok <- topic_matches(envelope, device, source) do
      ingest(envelope)
    end
  end

  def ingest_mqtt(levels, _payload), do: {:error, {:bad_topic, Enum.join(levels, "/")}}

  @doc """
  Validates an already-decoded envelope against the contract and stores it.
  A repeated `(device, stream, seq)` is accepted and reported as `:duplicate`.
  """
  @spec ingest(map()) :: ingest_result()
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

  @doc "Most recent reading for each source, across all devices."
  @spec latest_by_source() :: %{String.t() => Reading.t()}
  def latest_by_source do
    from(r in Reading,
      distinct: r.source,
      order_by: [asc: r.source, desc: r.ts, desc: r.seq]
    )
    |> Repo.all()
    |> Map.new(&{&1.source, &1})
  end

  defp decode(payload) do
    case JSON.decode(payload) do
      {:ok, envelope} -> {:ok, envelope}
      {:error, _} -> {:error, :invalid_json}
    end
  end

  defp topic_matches(%{"device" => device, "source" => source}, device, source), do: :ok

  defp topic_matches(_envelope, device, source),
    do: {:error, {:topic_mismatch, device: device, source: source}}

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
