defmodule Hub.Publisher.MqttTest do
  use Hub.PipelineCase, async: false

  alias Hub.Publisher.Mqtt
  alias Hub.Queue

  defmodule Forwarder do
    @moduledoc false
    # Subscriber handler: forwards everything to the test process.
    use Tortoise311.Handler

    @impl true
    def init([pid]), do: {:ok, pid}

    @impl true
    def subscription(status, topic, pid) do
      send(pid, {:subscription, status, topic})
      {:ok, pid}
    end

    @impl true
    def handle_message(_topic, payload, pid) do
      send(pid, {:mqtt, Jason.decode!(payload)})
      {:ok, pid}
    end
  end

  test "client id and connection spec follow the contract" do
    assert Mqtt.client_id(device: "pi4-a") == "hub-pi4-a"

    [%{start: {Tortoise311.Connection, :start_link, [conn]}}] =
      Mqtt.child_specs(device: "pi4-a", port: 1999)

    assert conn[:client_id] == "hub-pi4-a"
    assert {Tortoise311.Transport.Tcp, opts} = conn[:server]
    assert opts[:host] == ~c"localhost" and opts[:port] == 1999
  end

  @tag :mqtt
  test "publishes to a real broker on localhost:1883", %{tmp_dir: dir} do
    start_pipeline(dir,
      publisher: Mqtt,
      publisher_opts: [host: "localhost", port: 1883, publish_timeout_ms: 2_000],
      sources: [{Hub.Sources.Fake.Obd, interval_ms: 50}]
    )

    eventually(fn -> match?(%{readings: n} when n >= 5, Hub.Health.get("uplink")) end, 10_000)
  end

  @tag :mqtt
  test "a window of 32 arrives at a subscriber complete and in seq order", %{tmp_dir: dir} do
    start_store(dir)
    n = 500

    stream =
      for _ <- 1..n, reduce: nil do
        _ ->
          {:ok, env} =
            Queue.push(device: device(), source: "obd", type: "obd.snapshot", data: %{})

          env["stream"]
      end

    topic = "overlander/v1/#{device()}/#"

    start_supervised!(
      {Tortoise311.Connection,
       client_id: "#{device()}-test-sub",
       server: {Tortoise311.Transport.Tcp, host: ~c"localhost", port: 1883},
       handler: {Forwarder, [self()]},
       subscriptions: [{topic, 1}]},
      id: :subscriber
    )

    assert_receive {:subscription, :up, ^topic}, 5_000

    opts = [device: device(), host: "localhost", port: 1883, publish_timeout_ms: 2_000]
    for spec <- Mqtt.child_specs(opts), do: start_supervised!(spec)
    start_supervised!({Hub.Uplink, publisher: Mqtt, publisher_opts: opts, max_inflight: 32})

    seqs = receive_seqs(stream, n, [])
    assert seqs == Enum.to_list(0..(n - 1))
    eventually(fn -> Queue.depth() == 0 end, 10_000)
  end

  defp receive_seqs(_stream, 0, acc), do: Enum.reverse(acc)

  defp receive_seqs(stream, left, acc) do
    receive do
      {:mqtt, %{"stream" => ^stream, "seq" => seq}} -> receive_seqs(stream, left - 1, [seq | acc])
      {:mqtt, _other_stream} -> receive_seqs(stream, left, acc)
    after
      10_000 -> flunk("got #{length(acc)} messages, then nothing")
    end
  end
end
