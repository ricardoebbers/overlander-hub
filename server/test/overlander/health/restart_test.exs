defmodule Overlander.Health.RestartTest do
  @moduledoc """
  Restarting a process on the car hub from the health board (#82, ADR 0023):
  who may ask, which tiles, once a minute, only while the hub is connected,
  the hub's reply and whether the source came back. The test process plays
  the hub's channel; `OverlanderWeb.ReadingsChannelTest` covers the socket.
  """
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures
  import Overlander.EnvelopeFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Restart
  alias Overlander.Health
  alias Overlander.Health.RestartRequest
  alias Overlander.Telemetry

  @device "test-hub"

  setup do
    {owner, _auth} = owner_fixture()
    %{owner: owner, scope: Scope.for_user(owner)}
  end

  defp reading(source, seconds_ago, device \\ @device) do
    {:ok, :inserted, reading} =
      Telemetry.ingest(
        envelope(%{
          "source" => source,
          "type" => "#{source}.status",
          "device" => device,
          "ts" => ts_ago(seconds_ago),
          "data" => %{}
        })
      )

    reading
  end

  # The test process stands in for the hub's channel.
  defp connect_hub, do: Health.register_hub_channel(@device)

  describe "request_restart/3" do
    test "sends the hub a request in the contract and stores who asked", %{owner: owner} = ctx do
      reading("obd", 600)
      connect_hub()
      Health.subscribe_restarts()

      assert {:ok, request} = Health.request_restart(ctx.scope, "obd")

      assert_receive {:restart, %{"v" => 1, "id" => id, "target" => "obd"} = payload}
      assert :ok = Restart.validate_request(payload)
      assert_receive :restarts_changed
      assert id == request.id

      assert %RestartRequest{device: @device, source: "obd", user_id: user_id, result: nil} =
               Repo.get!(RestartRequest, id)

      assert user_id == owner.id
    end

    test "the hub's tile names the uplink, the other hub sources their own runner", ctx do
      reading("hub", 3600)
      reading("starlink", 600)
      connect_hub()

      assert {:ok, %{target: "uplink"}} = Health.request_restart(ctx.scope, "hub")
      assert_receive {:restart, %{"target" => "uplink"}}
      assert {:ok, %{target: "starlink"}} = Health.request_restart(ctx.scope, "starlink")
      assert_receive {:restart, %{"target" => "starlink"}}
    end

    test "goes to the device of the source's latest reading", ctx do
      reading("imu", 600, "other-hub")
      connect_hub()
      assert {:error, :not_connected} = Health.request_restart(ctx.scope, "imu")

      Health.register_hub_channel("other-hub")
      assert {:ok, %{device: "other-hub"}} = Health.request_restart(ctx.scope, "imu")
    end

    test "only the owner may ask", %{owner: owner} do
      {reader, _auth} = reader_fixture(owner)
      reading("obd", 600)
      connect_hub()

      assert {:error, :forbidden} = Health.request_restart(Scope.for_user(reader), "obd")
      refute_received {:restart, _}
      assert Repo.aggregate(RestartRequest, :count) == 0
    end

    test "only a yellow or red source that comes through the hub", ctx do
      reading("obd", 1)
      reading("iphone", 3600)
      connect_hub()

      # Green, never seen, the phone (not through the hub), not a source.
      for source <- ~w(obd bluetti iphone server nope) do
        assert {:error, :not_restartable} = Health.request_restart(ctx.scope, source)
      end

      # A source off on purpose is grey, so it has no button either.
      :ok = Health.set_expected_state(ctx.scope, "parked")
      reading("dashcam", 3600)
      assert {:error, :not_restartable} = Health.request_restart(ctx.scope, "dashcam")

      refute_received {:restart, _}
    end

    test "says when the hub is not connected, and sends and stores nothing", ctx do
      reading("obd", 600)

      assert {:error, :not_connected} = Health.request_restart(ctx.scope, "obd")
      assert Repo.aggregate(RestartRequest, :count) == 0
    end

    test "a second request within a minute is refused, so a double click is one restart", ctx do
      reading("obd", 600)
      connect_hub()
      now = DateTime.utc_now()

      assert {:ok, _} = Health.request_restart(ctx.scope, "obd", now)
      assert {:error, :too_soon} = Health.request_restart(ctx.scope, "obd", now)

      assert {:error, :too_soon} =
               Health.request_restart(ctx.scope, "obd", DateTime.add(now, 59))

      assert_receive {:restart, _}
      refute_received {:restart, _}

      # Another source is not held back.
      reading("imu", 600)
      assert {:ok, _} = Health.request_restart(ctx.scope, "imu", now)

      assert {:ok, _} = Health.request_restart(ctx.scope, "obd", DateTime.add(now, 61))
    end
  end

  describe "record_restart_reply/3 and restart_outcome/2" do
    setup ctx do
      reading("obd", 600)
      connect_hub()
      {:ok, request} = Health.request_restart(ctx.scope, "obd")
      %{request: request}
    end

    defp reply(request, result), do: %{"v" => 1, "id" => request.id, "result" => result}

    test "no reply yet is asked, and after a minute no answer", %{request: request} do
      assert Health.restart_outcome(request, request.inserted_at) == :asked
      assert Health.restart_outcome(request, DateTime.add(request.inserted_at, 61)) == :no_answer
    end

    test "ok waits for a fresh reading; one within the minute is back", %{request: request} do
      Health.subscribe_restarts()
      assert :ok = Health.record_restart_reply(@device, reply(request, "ok"))
      assert_receive :restarts_changed
      request = Repo.reload!(request)
      assert request.result == "ok" and request.replied_at

      assert Health.restart_outcome(request, DateTime.utc_now()) == :restarted
      assert Health.restart_outcome(request, DateTime.add(request.inserted_at, 61)) == :not_back

      reading("obd", 0)
      assert Health.restart_outcome(request, DateTime.utc_now()) == :back
      assert Health.restart_outcome(request, DateTime.add(request.inserted_at, 600)) == :back
    end

    test "a reading stale on arrival (a backlog), or from another device, is not a comeback", %{
      request: request
    } do
      :ok = Health.record_restart_reply(@device, reply(request, "ok"))
      # obd is stale after 10 s.
      reading("obd", 30)
      reading("obd", 0, "other-hub")

      assert Health.restart_outcome(Repo.reload!(request), DateTime.utc_now()) == :restarted
    end

    test "arrival is the server's clock: a hub clock a few seconds behind still comes back", %{
      request: request
    } do
      :ok = Health.record_restart_reply(@device, reply(request, "ok"))
      # Taken "before" the request by the hub's clock, received after it, fresh on arrival.
      reading("obd", 5)

      assert Health.restart_outcome(Repo.reload!(request), DateTime.utc_now()) == :back
    end

    test "a reading that arrived only after the minute is not a comeback", %{request: request} do
      :ok = Health.record_restart_reply(@device, reply(request, "ok"))
      # As if the request was made two minutes ago: today's reading came too late.
      request = %{Repo.reload!(request) | inserted_at: DateTime.add(DateTime.utc_now(), -120)}
      reading("obd", 0)

      assert Health.restart_outcome(request, DateTime.utc_now()) == :not_back
    end

    test "unknown source and refused say nothing was done", %{request: request} = ctx do
      :ok = Health.record_restart_reply(@device, reply(request, "unknown_source"))
      assert Health.restart_outcome(Repo.reload!(request), DateTime.utc_now()) == :unknown_source

      reading("imu", 600)
      {:ok, other} = Health.request_restart(ctx.scope, "imu")
      :ok = Health.record_restart_reply(@device, reply(other, "refused"))
      assert Health.restart_outcome(Repo.reload!(other), DateTime.utc_now()) == :refused
    end

    test "a reply outside the contract, for another device or answered twice is refused", %{
      request: request
    } do
      assert {:error, {:invalid_reply, _}} =
               Health.record_restart_reply(@device, reply(request, "rebooted"))

      assert {:error, {:invalid_reply, _}} =
               Health.record_restart_reply(@device, Map.put(reply(request, "ok"), "extra", 1))

      assert {:error, :unknown_request} =
               Health.record_restart_reply("other-hub", reply(request, "ok"))

      assert {:error, :unknown_request} =
               Health.record_restart_reply(@device, reply(%{id: Ecto.UUID.generate()}, "ok"))

      assert :ok = Health.record_restart_reply(@device, reply(request, "unknown_source"))

      assert {:error, :unknown_request} =
               Health.record_restart_reply(@device, reply(request, "ok"))

      assert Repo.reload!(request).result == "unknown_source"
    end

    test "restart_requests/2 lists the latest first with who asked", %{
      request: request,
      owner: owner
    } do
      now = DateTime.utc_now()
      assert [{listed, :asked}] = Health.restart_requests(DateTime.add(now, -300), now)
      assert listed.id == request.id
      assert listed.user.name == owner.name
    end

    test "restart_requests/2 keeps every request since the given time, and at least five", %{
      owner: owner
    } do
      now = DateTime.utc_now()

      old =
        for minutes <- 10..17 do
          Repo.insert!(%RestartRequest{
            id: Ecto.UUID.generate(),
            device: @device,
            source: "imu",
            target: "imu",
            user_id: owner.id,
            inserted_at: DateTime.add(now, -minutes * 60)
          })
        end

      # Since 5 minutes ago: the one from the setup, then the four latest old ones.
      ids = Health.restart_requests(DateTime.add(now, -300), now) |> Enum.map(&elem(&1, 0).id)
      assert length(ids) == 5
      assert tl(ids) == old |> Enum.take(4) |> Enum.map(& &1.id)

      # Since 15 minutes ago: six old ones and the setup's, more than five.
      assert length(Health.restart_requests(DateTime.add(now, -15 * 60 - 1), now)) == 7
    end
  end
end
