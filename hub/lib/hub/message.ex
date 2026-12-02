defmodule Hub.Message do
  @moduledoc """
  The telemetry envelope (contract v1, `contracts/message.schema.json`).

  Envelopes are plain maps with string keys, exactly as they travel on the
  wire. `new/1` builds one, `validate/1` checks it against the contract schema,
  which is read and compiled when this module compiles.
  """

  @schema_path Path.expand("../../../contracts/message.schema.json", __DIR__)
  @external_resource @schema_path

  @raw_schema @schema_path |> File.read!() |> Jason.decode!()
  @root JSV.build!(@raw_schema, formats: true)

  @sources @raw_schema |> get_in(["properties", "source", "enum"])
  @device_pattern @raw_schema |> get_in(["properties", "device", "pattern"])

  @version 1

  @type t :: %{required(String.t()) => term()}

  @doc "Contract version this module emits."
  @spec version() :: pos_integer()
  def version, do: @version

  @doc "Source ids allowed by the contract."
  @spec sources() :: [String.t()]
  def sources, do: @sources

  @doc "Whether `device` is a valid device id under the contract."
  @spec valid_device?(term()) :: boolean()
  def valid_device?(device) when is_binary(device),
    do: Regex.match?(Regex.compile!(@device_pattern), device)

  def valid_device?(_), do: false

  @doc """
  Builds an envelope. Required keys: `:source`, `:device`, `:stream`, `:seq`, `:type`,
  `:data`. `:ts` defaults to now and may be a `DateTime` or a string.

  Does not validate; see `validate/1` and `build/1`.
  """
  @spec new(map() | keyword()) :: t()
  def new(attrs) do
    attrs = Map.new(attrs)

    %{
      "v" => @version,
      "source" => Map.fetch!(attrs, :source),
      "device" => Map.fetch!(attrs, :device),
      "stream" => Map.fetch!(attrs, :stream),
      "ts" => attrs |> Map.get_lazy(:ts, &DateTime.utc_now/0) |> format_ts(),
      "seq" => Map.fetch!(attrs, :seq),
      "type" => Map.fetch!(attrs, :type),
      "data" => Map.fetch!(attrs, :data)
    }
  end

  @doc "Builds an envelope with `new/1` and validates it."
  @spec build(map() | keyword()) :: {:ok, t()} | {:error, term()}
  def build(attrs), do: attrs |> new() |> validate()

  @doc """
  Validates an envelope against the contract schema.

  Returns `{:ok, envelope}` or `{:error, errors}` where `errors` is the
  normalized JSV error map.
  """
  @spec validate(term()) :: {:ok, t()} | {:error, map()}
  def validate(envelope) do
    case JSV.validate(envelope, @root, cast: false) do
      {:ok, _} -> {:ok, envelope}
      {:error, err} -> {:error, JSV.normalize_error(err)}
    end
  end

  @doc "Formats a time as RFC 3339 UTC with millisecond precision and a trailing Z."
  @spec format_ts(DateTime.t() | String.t()) :: String.t()
  def format_ts(%DateTime{} = dt) do
    utc = DateTime.shift_zone!(dt, "Etc/UTC")
    {us, _precision} = utc.microsecond

    %{utc | microsecond: {div(us, 1_000) * 1_000, 3}}
    |> DateTime.to_iso8601()
  end

  def format_ts(ts) when is_binary(ts), do: ts

  @doc "MQTT topic for an envelope: `overlander/v1/<device>/<source>`."
  @spec topic(t()) :: String.t()
  def topic(%{"device" => device, "source" => source}),
    do: "overlander/v#{@version}/#{device}/#{source}"

  @doc "JSON payload for an envelope."
  @spec encode!(t()) :: String.t()
  def encode!(envelope), do: Jason.encode!(envelope)
end
