defmodule Hub.Publisher.Memory do
  @moduledoc """
  In-memory publisher for tests, demos and benchmarks: a fake server.

  `envelopes/0` keeps every envelope the "server" received, in arrival
  order, duplicates included. An envelope counts as received as soon as it
  is published; only its ack (the reply to `publish_async/2`) can be
  delayed, held back, lost or failed. Test controls:

    * `set_down/1` - server outage. While down, publishing returns
      `{:error, :server_down}`; going down also fails every ack still
      outstanding with `{:error, :server_down}` (the connection dropped).
    * `set_ack_delay/1` - every ack arrives this many ms after its publish
      (equal delays may still swap neighbours: a source of out-of-order
      acks).
    * `hold_acks/1` - while `true`, acks are kept back until
      `release_acks/1`; `held/0` lists the held seqs. Releasing in any
      order gives out-of-order acks.
    * `lose_ack/1` - the next publish of each given seq is received but
      its ack never comes.

  The reply follows the `Hub.Publisher` contract:
  `{{Hub.Publisher.Memory, :memory}, ref, result}`.
  """

  @behaviour Hub.Publisher

  use GenServer

  @tag {__MODULE__, :memory}

  @impl Hub.Publisher
  def child_specs(_opts), do: [__MODULE__]

  def start_link(_opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  @impl Hub.Publisher
  def publish_async(envelope, _opts), do: GenServer.call(__MODULE__, {:publish_async, envelope})

  @doc "Received envelopes, oldest first, duplicates included."
  @spec envelopes() :: [Hub.Message.t()]
  def envelopes, do: GenServer.call(__MODULE__, :envelopes)

  @doc "Simulates the server going down (`true`) or coming back (`false`)."
  @spec set_down(boolean()) :: :ok
  def set_down(down?), do: GenServer.call(__MODULE__, {:set_down, down?})

  @doc "Delays every later ack by `ms` (0: answer at once)."
  @spec set_ack_delay(non_neg_integer()) :: :ok
  def set_ack_delay(ms) when is_integer(ms) and ms >= 0,
    do: GenServer.call(__MODULE__, {:set, :ack_delay, ms})

  @doc "Holds acks back (`true`) until `release_acks/1`; `false` stops holding."
  @spec hold_acks(boolean()) :: :ok
  def hold_acks(hold?), do: GenServer.call(__MODULE__, {:set, :hold?, hold?})

  @doc "Seqs whose ack is held, in publish order."
  @spec held() :: [non_neg_integer()]
  def held, do: GenServer.call(__MODULE__, :held)

  @doc "Sends the held acks for `seqs` in the given order (`:all`: publish order)."
  @spec release_acks([non_neg_integer()] | :all) :: :ok
  def release_acks(seqs), do: GenServer.call(__MODULE__, {:release, seqs})

  @doc "The next publish of each of `seqs` is received but never acked."
  @spec lose_ack(non_neg_integer() | [non_neg_integer()]) :: :ok
  def lose_ack(seqs), do: GenServer.call(__MODULE__, {:lose_ack, List.wrap(seqs)})

  @doc "Forgets received envelopes."
  @spec clear() :: :ok
  def clear, do: GenServer.call(__MODULE__, :clear)

  # Server

  @impl GenServer
  def init(:ok) do
    {:ok,
     %{
       down?: false,
       envelopes: [],
       ack_delay: 0,
       hold?: false,
       # [{seq, pid, ref}], newest first
       held: [],
       lose: MapSet.new(),
       # ref => pid, for acks on a delay timer
       delayed: %{}
     }}
  end

  @impl GenServer
  def handle_call({:publish_async, _envelope}, _from, %{down?: true} = s),
    do: {:reply, {:error, :server_down}, s}

  def handle_call({:publish_async, envelope}, {pid, _}, s) do
    ref = make_ref()
    s = %{s | envelopes: [envelope | s.envelopes]}
    seq = envelope["seq"]

    s =
      cond do
        MapSet.member?(s.lose, seq) -> %{s | lose: MapSet.delete(s.lose, seq)}
        s.hold? -> %{s | held: [{seq, pid, ref} | s.held]}
        s.ack_delay > 0 -> delay_ack(s, pid, ref)
        true -> reply(pid, ref, :ok, s)
      end

    {:reply, {:ok, ref}, s}
  end

  def handle_call(:envelopes, _from, s), do: {:reply, Enum.reverse(s.envelopes), s}

  def handle_call({:set_down, true}, _from, s) do
    s = Enum.reduce(s.held, s, fn {_seq, pid, ref}, s -> reply(pid, ref, server_down(), s) end)
    s = Enum.reduce(s.delayed, s, fn {ref, pid}, s -> reply(pid, ref, server_down(), s) end)
    {:reply, :ok, %{s | down?: true, held: [], delayed: %{}}}
  end

  def handle_call({:set_down, false}, _from, s), do: {:reply, :ok, %{s | down?: false}}

  def handle_call({:set, key, value}, _from, s), do: {:reply, :ok, Map.put(s, key, value)}

  def handle_call(:held, _from, s),
    do: {:reply, s.held |> Enum.reverse() |> Enum.map(&elem(&1, 0)), s}

  def handle_call({:release, :all}, from, s) do
    handle_call({:release, s.held |> Enum.reverse() |> Enum.map(&elem(&1, 0))}, from, s)
  end

  def handle_call({:release, seqs}, _from, s) do
    s =
      Enum.reduce(seqs, s, fn seq, s ->
        case List.keytake(Enum.reverse(s.held), seq, 0) do
          {{^seq, pid, ref}, rest} -> reply(pid, ref, :ok, %{s | held: Enum.reverse(rest)})
          nil -> s
        end
      end)

    {:reply, :ok, s}
  end

  def handle_call({:lose_ack, seqs}, _from, s),
    do: {:reply, :ok, %{s | lose: MapSet.union(s.lose, MapSet.new(seqs))}}

  def handle_call(:clear, _from, s), do: {:reply, :ok, %{s | envelopes: []}}

  @impl GenServer
  def handle_info({:delayed_ack, ref}, s) do
    case Map.pop(s.delayed, ref) do
      {nil, _} -> {:noreply, s}
      {pid, delayed} -> {:noreply, reply(pid, ref, :ok, %{s | delayed: delayed})}
    end
  end

  defp delay_ack(s, pid, ref) do
    Process.send_after(self(), {:delayed_ack, ref}, s.ack_delay)
    %{s | delayed: Map.put(s.delayed, ref, pid)}
  end

  defp reply(pid, ref, result, s) do
    send(pid, {@tag, ref, result})
    s
  end

  defp server_down, do: {:error, :server_down}
end
