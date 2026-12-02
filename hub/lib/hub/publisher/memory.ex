defmodule Hub.Publisher.Memory do
  @moduledoc """
  In-memory publisher for tests and demos. Keeps every published
  `{topic, payload}` in order. `set_down/1` simulates a broker outage:
  while down, `publish/3` returns `{:error, :broker_down}`.
  """

  @behaviour Hub.Publisher

  use Agent

  @impl Hub.Publisher
  def child_specs(_opts), do: [__MODULE__]

  def start_link(_opts \\ []) do
    Agent.start_link(fn -> %{down?: false, messages: []} end, name: __MODULE__)
  end

  @impl Hub.Publisher
  def publish(topic, payload, _opts) do
    Agent.get_and_update(__MODULE__, fn
      %{down?: true} = s -> {{:error, :broker_down}, s}
      s -> {:ok, %{s | messages: [{topic, payload} | s.messages]}}
    end)
  end

  @doc "Published messages, oldest first."
  @spec messages() :: [{String.t(), binary()}]
  def messages, do: Agent.get(__MODULE__, &Enum.reverse(&1.messages))

  @doc "Published payloads decoded as envelopes, oldest first."
  @spec envelopes() :: [map()]
  def envelopes, do: Enum.map(messages(), fn {_topic, payload} -> Jason.decode!(payload) end)

  @doc "Simulates the broker going down (`true`) or coming back (`false`)."
  @spec set_down(boolean()) :: :ok
  def set_down(down?), do: Agent.update(__MODULE__, &%{&1 | down?: down?})

  @doc "Forgets published messages."
  @spec clear() :: :ok
  def clear, do: Agent.update(__MODULE__, &%{&1 | messages: []})
end
