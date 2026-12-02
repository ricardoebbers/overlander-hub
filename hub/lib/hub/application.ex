defmodule Hub.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # In test the pipeline is started per test (see test/support), so the
    # application itself starts nothing.
    children =
      if Application.get_env(:hub, :autostart, true),
        do: [{Hub.Pipeline, Hub.Config.load()}],
        else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: Hub.Supervisor)
  end
end
