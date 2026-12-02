defmodule Hub.Sources.Fake do
  @moduledoc """
  Shared helpers for the fake sources (CD-05).

  Every fake is deterministic for a given `:seed` option (default `1`): the
  same seed gives the same sequence of readings. Fakes also accept
  `:fail_every` (`n`): every n-th poll returns `{:error, :simulated_failure, state}`,
  to exercise error paths.
  """

  @type rng :: :rand.state()

  @doc "Common fake state from options: `%{rng, tick, fail_every}`."
  @spec init(keyword()) :: map()
  def init(opts) do
    seed = Keyword.get(opts, :seed, 1)

    %{
      rng: :rand.seed_s(:exsss, {seed, seed * 7 + 1, seed * 13 + 2}),
      tick: 0,
      fail_every: Keyword.get(opts, :fail_every)
    }
  end

  @doc """
  Advances the tick and either returns `{:fail, state}` (simulated failure)
  or `{:ok, state}`.
  """
  @spec tick(map()) :: {:ok | :fail, map()}
  def tick(%{tick: t, fail_every: n} = state) do
    state = %{state | tick: t + 1}
    if is_integer(n) and n > 0 and rem(t + 1, n) == 0, do: {:fail, state}, else: {:ok, state}
  end

  @doc "Uniform float in `[lo, hi)`, rounded to `digits`."
  @spec uniform(map(), number(), number(), non_neg_integer()) :: {float(), map()}
  def uniform(%{rng: rng} = state, lo, hi, digits \\ 2) do
    {x, rng} = :rand.uniform_s(rng)
    {Float.round(lo + x * (hi - lo), digits), %{state | rng: rng}}
  end

  @doc "Uniform integer in `lo..hi`."
  @spec integer(map(), integer(), integer()) :: {integer(), map()}
  def integer(%{rng: rng} = state, lo, hi) do
    {x, rng} = :rand.uniform_s(hi - lo + 1, rng)
    {lo + x - 1, %{state | rng: rng}}
  end

  @doc "Moves `value` by a random step in `[-step, step]`, clamped to `lo..hi`."
  @spec walk(map(), number(), number(), number(), number(), non_neg_integer()) ::
          {float(), map()}
  def walk(state, value, step, lo, hi, digits \\ 2) do
    {delta, state} = uniform(state, -step, step, 6)
    clamped = (value + delta) |> max(lo) |> min(hi)
    {Float.round(clamped * 1.0, digits), state}
  end
end
