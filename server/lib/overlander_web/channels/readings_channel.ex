defmodule OverlanderWeb.ReadingsChannel do
  @moduledoc """
  Takes the hub's readings, one `"reading"` push per envelope.

  The reply is the hub's acknowledgement, so it goes out only once the
  reading is settled:

    * `:ok` - stored, or already stored (a repeat of `(device, stream, seq)`).
    * `{:error, %{rejected: reason}}` - refused for good (it breaks the
      contract or names another device); sending it again would not help, so
      the hub drops it.
    * `{:error, %{reason: reason}}` - not stored yet: the envelope comes from a
      newer contract than this server knows. The hub keeps it and sends it
      again, so updating the server later loses nothing.

  Anything else (the database away) crashes the channel before any reply;
  the hub gets no acknowledgement and sends the reading again.

  The other way (ADR 0023): the channel joins `Overlander.HubChannels` under
  its device, pushes each `{:restart, request}` it is sent to the hub as
  `"restart"`, and stores the hub's `"restart_reply"` push
  (`Overlander.Health.record_restart_reply/3`): `:ok`, or `rejected` for a
  reply that breaks the contract or answers no open request of this device.
  """

  use Phoenix.Channel

  require Logger

  alias Overlander.Health
  alias Overlander.Telemetry

  @impl true
  def join("readings", _payload, socket) do
    :ok = Health.register_hub_channel(socket.assigns.device)
    {:ok, socket}
  end

  @impl true
  def handle_in("reading", envelope, socket) do
    device = socket.assigns.device

    case Telemetry.ingest_for(device, envelope) do
      {:ok, _outcome, _reading} ->
        {:reply, :ok, socket}

      {:error, {:newer_contract, _v} = reason} ->
        Logger.warning("hub #{device}: reading kept on the hub: #{inspect(reason)}")
        {:reply, {:error, %{reason: inspect(reason)}}, socket}

      {:error, reason} ->
        Logger.warning("hub #{device}: reading rejected: #{inspect(reason)}")
        {:reply, {:error, %{rejected: inspect(reason)}}, socket}
    end
  end

  def handle_in("restart_reply", reply, socket) do
    device = socket.assigns.device

    case Health.record_restart_reply(device, reply) do
      :ok ->
        {:reply, :ok, socket}

      {:error, reason} ->
        Logger.warning("hub #{device}: restart reply rejected: #{inspect(reason)}")
        {:reply, {:error, %{rejected: inspect(reason)}}, socket}
    end
  end

  @impl true
  def handle_info({:restart, request}, socket) do
    push(socket, "restart", request)
    {:noreply, socket}
  end
end
