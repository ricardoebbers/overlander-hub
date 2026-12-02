defmodule Hub.Pipeline do
  @moduledoc """
  The collector's supervision tree (`rest_for_one`, in this order):

      Hub.Health
      Hub.Store                 SQLite: seq counters + outbox
      Hub.Source.Supervisor     one Hub.Source.Runner per source (one_for_one)
      Hub.Heartbeat
      <publisher children>      e.g. the Tortoise311 connection
      Hub.Uplink                queue -> publisher

  If the store restarts, everything after it restarts too. A publisher
  restart only restarts the uplink; sources keep filling the queue.

  Options are those returned by `Hub.Config.load/0`.
  """

  use Supervisor

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    device = Keyword.fetch!(opts, :device)
    publisher = Keyword.fetch!(opts, :publisher)
    publisher_opts = Keyword.get(opts, :publisher_opts, []) |> Keyword.put(:device, device)

    children =
      [
        Hub.Health,
        {Hub.Store, data_dir: Keyword.fetch!(opts, :data_dir)},
        {Hub.Source.Supervisor, device: device, sources: Keyword.get(opts, :sources, [])},
        {Hub.Heartbeat,
         device: device, interval_ms: Keyword.get(opts, :heartbeat_interval_ms, 30_000)}
      ] ++
        publisher.child_specs(publisher_opts) ++
        [
          {Hub.Uplink,
           Keyword.merge(Keyword.get(opts, :uplink, []),
             publisher: publisher,
             publisher_opts: publisher_opts
           )}
        ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
