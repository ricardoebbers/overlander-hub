defmodule Hub.Config do
  @moduledoc """
  Reads the `:hub` application environment into the options `Hub.Pipeline`
  takes. See `config/config.exs` for every key and its default.
  """

  alias Hub.Message

  @doc "Pipeline options from the application environment, validated."
  @spec load() :: keyword()
  def load do
    env = Application.get_all_env(:hub)

    from_env(env)
  end

  @doc "Pipeline options from a keyword list shaped like the `:hub` env."
  @spec from_env(keyword()) :: keyword()
  def from_env(env) do
    device = Keyword.get(env, :device_id, "dev-hub")

    unless Message.valid_device?(device) do
      raise ArgumentError,
            "invalid :device_id #{inspect(device)}: must match the contract's device pattern"
    end

    [
      device: device,
      data_dir: env |> Keyword.get(:data_dir, "data") |> Path.expand(),
      publisher: Keyword.get(env, :publisher, Hub.Publisher.Mqtt),
      publisher_opts: env |> Keyword.get(:mqtt, []) |> Keyword.put(:device, device),
      heartbeat_interval_ms: Keyword.get(env, :heartbeat_interval_ms, 30_000),
      uplink: Keyword.get(env, :uplink, []),
      sources: sources(env)
    ]
  end

  # A configured replay replaces the hardware sources.
  defp sources(env) do
    case Keyword.get(env, :replay) do
      nil -> Keyword.get(env, :sources, [])
      replay_opts -> [{Hub.Replay, replay_opts}]
    end
  end
end
