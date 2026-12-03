defmodule Overlander.Config do
  @moduledoc """
  The app's settings (`config :overlander, key, ...`) where a test may change
  one for itself: `put/2` sets a value seen by the calling process and the
  processes it starts (a LiveView, a task: those whose `$callers` lead to it),
  so tests that point a service at their own fake run side by side (#228).
  Nothing but tests calls `put/2`; everywhere else this reads the application
  environment.
  """

  @doc "The setting `key`, raising if it is not set (`Application.fetch_env!/2`)."
  @spec fetch!(atom()) :: term()
  def fetch!(key) do
    case own(key) do
      {:ok, value} -> value
      :error -> Application.fetch_env!(:overlander, key)
    end
  end

  @doc "The setting `key`, or `default` (`Application.get_env/3`)."
  @spec get(atom(), term()) :: term()
  def get(key, default) do
    case own(key) do
      {:ok, value} -> value
      :error -> Application.get_env(:overlander, key, default)
    end
  end

  @doc "Tests only: `value` for `key` in this process and those it starts."
  @spec put(atom(), term()) :: :ok
  def put(key, value) do
    Process.put({__MODULE__, key}, {:ok, value})
    :ok
  end

  # The first value put by this process or the one that started it, and so on.
  defp own(key) do
    Enum.find_value([self() | Process.get(:"$callers", [])], :error, fn pid ->
      case Process.info(pid, {:dictionary, {__MODULE__, key}}) do
        {_item, {:ok, value}} -> {:ok, value}
        _undefined_or_gone -> nil
      end
    end)
  end
end
