defmodule OverlanderWeb.HubSocket do
  @moduledoc """
  WebSocket the hub sends its readings on (ADR 0004, `contracts/README.md`).

  The hub authenticates with its ingest token, passed through Phoenix's
  `auth_token` (the `Sec-WebSocket-Protocol` header, never the URL). An
  unknown or revoked token gets a 403 before the upgrade. Revoking a token
  also closes the sockets already open with it (`IngestTokens.revoke/1`).
  """

  use Phoenix.Socket

  alias Overlander.Telemetry.IngestTokens

  channel "readings", OverlanderWeb.ReadingsChannel

  @impl true
  def connect(_params, socket, connect_info) do
    case IngestTokens.verify(connect_info[:auth_token]) do
      {:ok, token} -> {:ok, assign(socket, device: token.device, token_id: token.id)}
      :error -> :error
    end
  end

  @impl true
  def id(socket), do: IngestTokens.socket_id(socket.assigns.token_id)
end
