defmodule Hub.PipelineCase do
  @moduledoc """
  Starts pieces of the hub under the test supervisor with a fresh temporary
  data dir. The hub uses registered names, so these tests are not async.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Hub.PipelineCase
      @moduletag :tmp_dir
    end
  end

  @device "test-hub"

  @doc "Device id used by the helpers."
  def device, do: @device

  @doc "Starts Health and Store on `dir`."
  def start_store(dir) do
    ExUnit.Callbacks.start_supervised!(Hub.Health)
    ExUnit.Callbacks.start_supervised!({Hub.Store, data_dir: dir})
    :ok
  end

  @doc "Starts the whole pipeline with the Memory publisher and fast timers."
  def start_pipeline(dir, opts \\ []) do
    opts =
      Keyword.merge(
        [
          device: @device,
          data_dir: dir,
          publisher: Hub.Publisher.Memory,
          publisher_opts: [],
          heartbeat_interval_ms: 60_000,
          uplink: [
            idle_ms: 20,
            backoff_min_ms: 20,
            backoff_max_ms: 100,
            max_inflight: 8,
            ack_timeout_ms: 500
          ],
          sources: []
        ],
        opts
      )

    ExUnit.Callbacks.start_supervised!({Hub.Pipeline, opts})
  end

  @doc "Polls `fun` until it returns a truthy value, or flunks after `timeout` ms."
  def eventually(fun, timeout \\ 3_000, step \\ 20) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline, step)
  end

  defp do_eventually(fun, deadline, step) do
    if result = fun.() do
      result
    else
      if System.monotonic_time(:millisecond) > deadline do
        ExUnit.Assertions.flunk("condition not met in time")
      else
        Process.sleep(step)
        do_eventually(fun, deadline, step)
      end
    end
  end
end
