defmodule OverlanderWeb.OverlandController do
  @moduledoc """
  Receiver for the Overland iOS app (phone location feed).

  The app is pointed at `/api/overland` and authenticates with an ingest token,
  either as `Authorization: Bearer <token>` or, for the app's simplest setup,
  as `/api/overland?token=<token>`. A Bearer header wins when both are present.

  Overland resends a batch until it gets HTTP 200 with `{"result":"ok"}`, so
  that reply is sent only after the batch is stored. Points that can never be
  stored are skipped (see `Overlander.Telemetry.Overland`) rather than failing
  the batch, so a single bad point cannot make the phone retry forever.
  """
  use OverlanderWeb, :controller

  require Logger

  alias Overlander.Telemetry.IngestTokens
  alias Overlander.Telemetry.Overland

  plug :authenticate

  def create(conn, %{"locations" => locations}) when is_list(locations) do
    max = Overland.max_batch()

    if length(locations) > max do
      conn
      |> put_status(:request_entity_too_large)
      |> json(%{error: "too many locations in one batch", max: max})
    else
      token = conn.assigns.ingest_token
      summary = Overland.ingest_batch(locations, token)

      Logger.info(
        "overland: #{token.device} sent #{length(locations)} points " <>
          "(#{summary.inserted} new, #{summary.duplicate} duplicate, #{summary.skipped} skipped)"
      )

      json(conn, %{result: "ok"})
    end
  end

  def create(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: ~s(expected a JSON object with a "locations" array)})
  end

  defp authenticate(conn, _opts) do
    conn = fetch_query_params(conn)

    with raw when is_binary(raw) <- raw_token(conn),
         {:ok, token} <- IngestTokens.verify(raw) do
      assign(conn, :ingest_token, token)
    else
      _missing_or_invalid ->
        conn
        |> put_resp_header("www-authenticate", "Bearer")
        |> put_status(:unauthorized)
        |> json(%{error: "missing, invalid or revoked ingest token"})
        |> halt()
    end
  end

  defp raw_token(conn) do
    bearer_token =
      case get_req_header(conn, "authorization") do
        [header | _] -> bearer(header)
        [] -> nil
      end

    bearer_token || conn.query_params["token"]
  end

  defp bearer(header) do
    case String.split(header, " ", parts: 2) do
      [scheme, token] -> if String.downcase(scheme) == "bearer", do: String.trim(token)
      _other -> nil
    end
  end
end
