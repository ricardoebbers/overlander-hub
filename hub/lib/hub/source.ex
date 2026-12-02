defmodule Hub.Source do
  @moduledoc """
  Behaviour for anything that produces readings: real drivers, fakes, replay.

  A source is polled by its own `Hub.Source.Runner`. Each poll returns a list
  of readings; the runner stamps each one with the UTC time and the device's
  next seq and enqueues it.

  A reading is `{type, data}`, where `type` matches the contract's type
  pattern (e.g. `"obd.snapshot"`) and `data` is a map with string keys.
  A source that relays several sources (the replay) may return
  `{source, type, data}` to override `source_id/0` for that reading.

  Configure a source as `{module, opts}`. Options every runner understands:
  `:interval_ms` (defaults to `c:default_interval_ms/0`) and `:name`
  (the key in `Hub.Health`, defaults to `c:name/0` or `c:source_id/0`). The rest is
  passed to `c:init/1`.
  """

  @type reading ::
          {type :: String.t(), data :: map()}
          | {source :: String.t(), type :: String.t(), data :: map()}

  @doc "Contract source id, one of the schema's `source` enum values."
  @callback source_id() :: String.t()

  @doc "Name in `Hub.Health` when the config gives none (defaults to `c:source_id/0`)."
  @callback name() :: String.t()

  @doc "Poll interval used when the config does not set `:interval_ms`."
  @callback default_interval_ms() :: pos_integer()

  @callback init(opts :: keyword()) :: {:ok, state :: term()} | {:error, reason :: term()}

  @callback poll(state :: term()) ::
              {:ok, [reading()], state :: term()} | {:error, reason :: term(), state :: term()}

  @optional_callbacks name: 0
end
