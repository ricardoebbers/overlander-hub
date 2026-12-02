defmodule Hub.Test.ScriptedSource do
  @moduledoc """
  Test source driven by functions in its options:

    * `:init` - `fn opts -> {:ok, state} | {:error, reason} end`
    * `:poll` - `fn state -> poll result end`
    * `:source_id` is fixed to "obd".
  """

  @behaviour Hub.Source

  @impl true
  def source_id, do: "obd"

  @impl true
  def default_interval_ms, do: 20

  @impl true
  def init(opts) do
    init = Keyword.get(opts, :init, fn _ -> {:ok, nil} end)

    with {:ok, inner} <- init.(opts) do
      {:ok, %{poll: Keyword.fetch!(opts, :poll), inner: inner}}
    end
  end

  @impl true
  def poll(%{poll: poll, inner: inner} = state) do
    case poll.(inner) do
      {:ok, readings, inner} -> {:ok, readings, %{state | inner: inner}}
      {:error, reason, inner} -> {:error, reason, %{state | inner: inner}}
    end
  end
end
