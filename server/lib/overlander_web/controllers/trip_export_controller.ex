defmodule OverlanderWeb.TripExportController do
  @moduledoc "Downloads a whole trip as `contracts/trip.schema.json` (AD-07). Owner only."
  use OverlanderWeb, :controller

  alias Overlander.Trips

  def show(conn, %{"id" => id}) do
    with {trip_id, ""} <- Integer.parse(id),
         %Trips.Trip{} = trip <- Trips.get_trip(conn.assigns.current_scope, trip_id) do
      send_download(conn, {:binary, Jason.encode!(Trips.export_trip(trip), pretty: true)},
        filename: "#{trip.name}.json",
        content_type: "application/json"
      )
    else
      _ -> conn |> put_status(:not_found) |> text("Not found")
    end
  end
end
