defmodule Hub.Publisher.ChannelTest do
  @moduledoc """
  `Hub.Publisher.Channel` against Slipstream's simulated server: what each
  server reply means for the outbox. The real server is covered by
  `server/test/overlander_web/channels/readings_channel_test.exs`.
  """
  use ExUnit.Case, async: false
  use Slipstream.SocketTest

  import ExUnit.CaptureLog

  alias Hub.Publisher.Channel

  @tag_ {Channel, :channel}
  @envelope %{"device" => "pi4-a", "seq" => 0}

  setup do
    start_supervised!(Hub.Health)

    start_supervised!(
      {Channel,
       url: "ws://localhost:4000/hub/websocket", token: "token-de-teste", test_mode?: true}
    )

    connect_and_assert_join Channel, "readings", %{}, :ok
    :ok
  end

  test "a stored reading is acked" do
    {task, push_ref} = publish()
    reply(Channel, push_ref, :ok)
    assert {:ok, _ref, :ok} = Task.await(task)
  end

  test "a reading the server rejected for good is acked, so it leaves the outbox" do
    {task, push_ref} = publish()

    log =
      capture_log(fn ->
        reply(Channel, push_ref, {:error, %{"rejected" => "{:invalid_envelope, []}"}})
        assert {:ok, _ref, :ok} = Task.await(task)
      end)

    assert log =~ "rejected for good"
  end

  test "any other error reply is a failure, so the reading is sent again" do
    {task, push_ref} = publish()
    reply(Channel, push_ref, {:error, %{"reason" => "unmatched topic"}})
    assert {:ok, _ref, {:error, {:reply, _}}} = Task.await(task)
  end

  test "a dropped connection fails every push still waiting" do
    {task, _push_ref} = publish()

    capture_log(fn ->
      disconnect(Channel, :closed_by_remote)
      assert {:ok, _ref, {:error, :disconnected}} = Task.await(task)
    end)
  end

  test "without an ingest token it does not connect, and says so in Health" do
    stop_supervised!(Channel)

    log =
      capture_log(fn ->
        start_supervised!({Channel, url: "ws://localhost:4000/hub/websocket"})
        assert {:error, :not_joined} = Channel.publish_async(@envelope, [])
      end)

    assert log =~ "no ingest token"
    assert %{status: :error, last_error: :missing_ingest_token} = Hub.Health.get("server")
  end

  # Publishes from another process (as Hub.Uplink does): this test process
  # plays the server, so it must be free to answer the push. Returns the
  # task, which ends with {:ok, ref, result} once the reply arrives.
  defp publish do
    task =
      Task.async(fn ->
        {:ok, ref} = Channel.publish_async(@envelope, [])

        receive do
          {@tag_, ^ref, result} -> {:ok, ref, result}
        after
          2_000 -> :no_reply
        end
      end)

    assert_push "readings", "reading", @envelope, push_ref
    {task, push_ref}
  end
end
