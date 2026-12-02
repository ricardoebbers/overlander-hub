defmodule OverlanderWeb.ReadingsChannelTest do
  @moduledoc """
  The hub's socket and channel: the ingest token at connect, the contract
  corpus through the channel, and the acknowledgement the hub relies on.
  """
  # Channel processes write through the shared sandbox.
  use Overlander.DataCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.ChannelTest

  alias Overlander.Telemetry.IngestTokens
  alias Overlander.Telemetry.Reading
  alias OverlanderWeb.HubSocket

  @endpoint OverlanderWeb.Endpoint
  @corpus Path.expand("../../../../contracts/examples/message", __DIR__)
  @device "pi4-a"

  setup do
    {:ok, raw, token} = IngestTokens.create("Hub de teste", @device)
    %{raw: raw, token: token}
  end

  describe "connect" do
    test "takes the device from a live ingest token", %{raw: raw, token: token} do
      assert {:ok, socket} = connect(HubSocket, %{}, connect_info: %{auth_token: raw})
      assert socket.assigns.device == @device
      assert HubSocket.id(socket) == "ingest_token:#{token.id}"
    end

    test "refuses a missing, unknown or revoked token", %{raw: raw, token: token} do
      assert :error = connect(HubSocket, %{}, connect_info: %{})
      assert :error = connect(HubSocket, %{}, connect_info: %{auth_token: "not-a-token"})

      {:ok, _} = IngestTokens.revoke(token)
      assert :error = connect(HubSocket, %{}, connect_info: %{auth_token: raw})
    end

    test "revoking the token closes the sockets open with it", %{raw: raw, token: token} do
      {:ok, socket} = connect(HubSocket, %{}, connect_info: %{auth_token: raw})
      @endpoint.subscribe(HubSocket.id(socket))

      {:ok, _} = IngestTokens.revoke(token)

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: topic}
      assert topic == HubSocket.id(socket)
    end
  end

  describe "readings" do
    setup %{raw: raw} do
      {:ok, socket} = connect(HubSocket, %{}, connect_info: %{auth_token: raw})
      {:ok, _reply, socket} = subscribe_and_join(socket, "readings", %{})
      %{socket: socket}
    end

    test "every valid example in the corpus is stored before the ack" do
      for file <- Path.wildcard(Path.join([@corpus, "valid", "*.json"])) do
        envelope = file |> File.read!() |> JSON.decode!()
        # The corpus has more than one device; each sends with its own token.
        {:ok, raw, _token} = IngestTokens.create("Teste", envelope["device"])
        {:ok, socket} = connect(HubSocket, %{}, connect_info: %{auth_token: raw})
        {:ok, _reply, socket} = subscribe_and_join(socket, "readings", %{})
        ref = push(socket, "reading", envelope)
        assert_reply ref, :ok, %{}, 2_000

        assert Repo.get_by(Reading,
                 device: envelope["device"],
                 stream: envelope["stream"],
                 seq: envelope["seq"]
               ),
               "#{Path.basename(file)} was acked but not stored"
      end
    end

    test "every invalid example is rejected for good and not stored", %{socket: socket} do
      capture_log(fn ->
        for file <- Path.wildcard(Path.join([@corpus, "invalid", "*.json"])) do
          ref = push(socket, "reading", file |> File.read!() |> JSON.decode!())
          assert_reply ref, :error, %{rejected: _reason}, 2_000
        end
      end)

      assert Repo.aggregate(Reading, :count) == 0
    end

    test "a reading for another device is rejected", %{socket: socket} do
      envelope = "hub-heartbeat" |> example() |> Map.put("device", "other-hub")

      log =
        capture_log(fn ->
          ref = push(socket, "reading", envelope)
          assert_reply ref, :error, %{rejected: reason}
          assert reason =~ "not_from_device"
        end)

      assert log =~ "reading rejected"
      assert Repo.aggregate(Reading, :count) == 0
    end

    test "a repeated reading is acked and stored once", %{socket: socket} do
      envelope = example("hub-heartbeat")

      for _ <- 1..2 do
        ref = push(socket, "reading", envelope)
        assert_reply ref, :ok
      end

      assert Repo.aggregate(Reading, :count) == 1
    end
  end

  describe "over HTTP" do
    setup do
      pid =
        start_supervised!(
          {Bandit, plug: @endpoint, scheme: :http, ip: :loopback, port: 0, startup_log: false}
        )

      {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
      %{port: port}
    end

    test "the token travels in Sec-WebSocket-Protocol, as the hub sends it", ctx do
      assert upgrade(ctx.port, "phoenix, base64url.bearer.phx." <> b64(ctx.raw)) =~
               "HTTP/1.1 101"

      assert upgrade(ctx.port, "phoenix, base64url.bearer.phx." <> b64("not-a-token")) =~
               "HTTP/1.1 403"

      assert upgrade(ctx.port, nil) =~ "HTTP/1.1 403"
    end
  end

  defp example(name),
    do: Path.join([@corpus, "valid", name <> ".json"]) |> File.read!() |> JSON.decode!()

  defp b64(raw), do: Base.encode64(raw, padding: false)

  # The status line of a WebSocket upgrade request to /hub/websocket.
  defp upgrade(port, subprotocols) do
    {:ok, socket} = :gen_tcp.connect(~c"localhost", port, [:binary, active: false])

    headers =
      [
        "GET /hub/websocket?vsn=2.0.0 HTTP/1.1",
        "Host: localhost",
        "Connection: Upgrade",
        "Upgrade: websocket",
        "Sec-WebSocket-Version: 13",
        "Sec-WebSocket-Key: " <> Base.encode64(:crypto.strong_rand_bytes(16)),
        subprotocols && "Sec-WebSocket-Protocol: " <> subprotocols
      ]
      |> Enum.reject(&is_nil/1)

    :ok = :gen_tcp.send(socket, Enum.join(headers, "\r\n") <> "\r\n\r\n")
    {:ok, response} = :gen_tcp.recv(socket, 0, 2_000)
    :gen_tcp.close(socket)
    response
  end
end
