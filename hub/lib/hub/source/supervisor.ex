defmodule Hub.Source.Supervisor do
  @moduledoc """
  Supervises one `Hub.Source.Runner` per configured source (`one_for_one`),
  so a crashing source restarts alone. Allows more restarts than the
  default because hardware sources fail more often than code does.
  """

  use Supervisor

  @doc "Options: `:device`, `:sources` (list of `{module, opts}`)."
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    device = Keyword.fetch!(opts, :device)

    children =
      opts
      |> Keyword.get(:sources, [])
      |> Enum.map(&normalize/1)
      |> Enum.map(fn {module, source_opts} ->
        {Hub.Source.Runner, {module, Keyword.put_new(source_opts, :device, device)}}
      end)

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 10, max_seconds: 60)
  end

  defp normalize({module, opts}) when is_atom(module) and is_list(opts), do: {module, opts}
  defp normalize(module) when is_atom(module), do: {module, []}
end
