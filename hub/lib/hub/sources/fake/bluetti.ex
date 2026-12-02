defmodule Hub.Sources.Fake.Bluetti do
  @moduledoc """
  Fake portable power station. One `bluetti.status` reading per poll:
  `soc_pct`, `input_w`, `output_w`. Options: `:seed`, `:fail_every`.
  """

  @behaviour Hub.Source

  alias Hub.Sources.Fake

  @impl true
  def source_id, do: "bluetti"

  @impl true
  def default_interval_ms, do: 10_000

  @impl true
  def init(opts), do: {:ok, opts |> Fake.init() |> Map.put(:soc, 80.0)}

  @impl true
  def poll(state) do
    case Fake.tick(state) do
      {:fail, state} ->
        {:error, :simulated_failure, state}

      {:ok, state} ->
        {input_w, state} = Fake.integer(state, 0, 400)
        {output_w, state} = Fake.integer(state, 20, 300)
        {soc, state} = Fake.walk(state, state.soc + (input_w - output_w) / 2_000, 0.3, 5, 100, 1)

        data = %{"soc_pct" => soc, "input_w" => input_w, "output_w" => output_w}
        {:ok, [{"bluetti.status", data}], %{state | soc: soc}}
    end
  end
end
