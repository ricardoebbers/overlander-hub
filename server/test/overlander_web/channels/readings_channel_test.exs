defmodule OverlanderWeb.ReadingsChannelTest do
  @moduledoc """
  The hub's socket and channel: the ingest token at connect, the contract
  corpus through the channel, and the acknowledgement the hub relies on.
  """
  # Channel processes write through the shared sandbox.
  use Overlander.DataCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.ChannelTest

  import Overlander.AccountsFixtures, only: [owner_fixture: 0]
  import Overlander.EnvelopeFixtures, only: [envelope: 1, ts_ago: 1]

  alias Overlander.Accounts.Scope
  alias Overlander.Health
  alias Overlander.Telemetry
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
        for file <- Path.wildcard(Path.join([@corpus, "invalid", "*.json"])),
            envelope = file |> File.read!() |> JSON.decode!(),
            envelope["v"] == 1 do
          ref = push(socket, "reading", envelope)
          assert_reply ref, :error, %{rejected: _reason}, 2_000
        end
      end)

      assert Repo.aggregate(Reading, :count) == 0
    end

    test "a newer contract version is not rejected, so the hub keeps it", %{socket: socket} do
      envelope = "hub-heartbeat" |> example() |> Map.put("v", 2)

      log =
        capture_log(fn ->
          ref = push(socket, "reading", envelope)
          assert_reply ref, :error, %{reason: reason}
          assert reason =~ "newer_contract"
        end)

      assert log =~ "kept on the hub"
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

  describe "restart (ADR 0023)" do
    setup %{raw: raw} do
      {:ok, socket} = connect(HubSocket, %{}, connect_info: %{auth_token: raw})
      {:ok, _reply, socket} = subscribe_and_join(socket, "readings", %{})

      {:ok, :inserted, _} =
        Telemetry.ingest(envelope(%{"device" => @device, "ts" => ts_ago(600)}))

      {owner, _auth} = owner_fixture()
      %{socket: socket, scope: Scope.for_user(owner)}
    end

    test "a request reaches the hub's socket as a restart push, and its reply is stored", ctx do
      {:ok, request} = Health.request_restart(ctx.scope, "obd")

      assert_push "restart", %{"v" => 1, "id" => id, "target" => "obd"}
      assert id == request.id

      ref = push(ctx.socket, "restart_reply", %{"v" => 1, "id" => id, "result" => "ok"})
      assert_reply ref, :ok
      assert Repo.reload!(request).result == "ok"
    end

    test "only the hub of the source's device gets it", ctx do
      {:ok, other_raw, _} = IngestTokens.create("Outro hub", "other-hub")
      {:ok, other} = connect(HubSocket, %{}, connect_info: %{auth_token: other_raw})
      {:ok, _reply, _other} = subscribe_and_join(other, "readings", %{})

      {:ok, _request} = Health.request_restart(ctx.scope, "obd")

      # Both sockets push to this test process; one restart push means one hub.
      assert_push "restart", %{"target" => "obd"}
      refute_push "restart", _
    end

    test "a hub that reconnected while its old channel lingers gets the request once", ctx do
      {:ok, again} = connect(HubSocket, %{}, connect_info: %{auth_token: ctx.raw})
      {:ok, _reply, _newest} = subscribe_and_join(again, "readings", %{})

      {:ok, _request} = Health.request_restart(ctx.scope, "obd")

      # Both channels push to this test process: one push means one channel.
      assert_push "restart", %{"target" => "obd"}
      refute_push "restart", _
    end

    test "a reply outside the contract, or for no open request of this device, is rejected",
         ctx do
      {:ok, request} = Health.request_restart(ctx.scope, "obd")

      capture_log(fn ->
        for bad <- [
              %{"v" => 1, "id" => request.id, "result" => "rebooted"},
              %{"v" => 1, "id" => Ecto.UUID.generate(), "result" => "ok"},
              %{"id" => request.id}
            ] do
          ref = push(ctx.socket, "restart_reply", bad)
          assert_reply ref, :error, %{rejected: _}
        end
      end)

      assert Repo.reload!(request).result == nil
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

    test "revoking the token closes a hub's open socket", ctx do
      {:ok, socket} = :gen_tcp.connect(~c"localhost", ctx.port, [:binary, active: false])

      :ok =
        :gen_tcp.send(socket, upgrade_request("phoenix, base64url.bearer.phx." <> b64(ctx.raw)))

      assert {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(socket, 0, 2_000)

      # The 101 goes out before the socket process subscribes to its id; a
      # heartbeat reply shows it has, so the revoke below cannot slip past it.
      :ok = :gen_tcp.send(socket, client_text_frame(~s([null,"1","phoenix","heartbeat",{}])))
      assert {:ok, <<0x81, _rest::binary>>} = :gen_tcp.recv(socket, 0, 2_000)

      {:ok, _} = IngestTokens.revoke(ctx.token)

      assert closed?(socket)
    end
  end

  defp example(name),
    do: Path.join([@corpus, "valid", name <> ".json"]) |> File.read!() |> JSON.decode!()

  defp b64(raw), do: Base.encode64(raw, padding: false)

  # The response to a WebSocket upgrade request to /hub/websocket.
  defp upgrade(port, subprotocols) do
    {:ok, socket} = :gen_tcp.connect(~c"localhost", port, [:binary, active: false])
    :ok = :gen_tcp.send(socket, upgrade_request(subprotocols))
    {:ok, response} = :gen_tcp.recv(socket, 0, 2_000)
    :gen_tcp.close(socket)
    response
  end

  defp upgrade_request(subprotocols) do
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

    Enum.join(headers, "\r\n") <> "\r\n\r\n"
  end

  # A masked text frame, as a client must send it (RFC 6455), for payloads
  # under 126 bytes.
  defp client_text_frame(text) when byte_size(text) < 126 do
    mask = :crypto.strong_rand_bytes(4)

    masked =
      text
      |> :binary.bin_to_list()
      |> Enum.with_index()
      |> Enum.map(fn {byte, i} -> Bitwise.bxor(byte, :binary.at(mask, rem(i, 4))) end)

    <<0x81, 1::1, byte_size(text)::7, mask::binary, :erlang.list_to_binary(masked)::binary>>
  end

  # Reads (and drops) whatever the server sends, such as a close frame, until
  # it closes the connection.
  defp closed?(socket) do
    case :gen_tcp.recv(socket, 0, 2_000) do
      {:ok, _frame} -> closed?(socket)
      {:error, :closed} -> true
      {:error, :timeout} -> false
    end
  end
end
