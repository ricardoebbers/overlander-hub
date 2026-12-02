defmodule Hub.Sources.Fake.Imu do
  @moduledoc """
  Fake motion sensor. One `imu.summary` reading per poll (1 Hz by default):
  acceleration `ax`, `ay`, `az` in g and rotation `gx`, `gy`, `gz` in deg/s.
  Options: `:seed`, `:fail_every`.
  """

  @behaviour Hub.Source

  alias Hub.Sources.Fake

  @impl true
  def source_id, do: "imu"

  @impl true
  def default_interval_ms, do: 1_000

  @impl true
  def init(opts), do: {:ok, Fake.init(opts)}

  @impl true
  def poll(state) do
    case Fake.tick(state) do
      {:fail, state} ->
        {:error, :simulated_failure, state}

      {:ok, state} ->
        {ax, state} = Fake.uniform(state, -0.15, 0.15, 3)
        {ay, state} = Fake.uniform(state, -0.15, 0.15, 3)
        {az, state} = Fake.uniform(state, 0.9, 1.1, 3)
        {gx, state} = Fake.uniform(state, -3, 3)
        {gy, state} = Fake.uniform(state, -3, 3)
        {gz, state} = Fake.uniform(state, -8, 8)

        data = %{"ax" => ax, "ay" => ay, "az" => az, "gx" => gx, "gy" => gy, "gz" => gz}
        {:ok, [{"imu.summary", data}], state}
    end
  end
end
