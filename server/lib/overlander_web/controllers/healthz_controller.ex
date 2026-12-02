defmodule OverlanderWeb.HealthzController do
  @moduledoc """
  Liveness probe for Fly.io: answers as long as the endpoint serves requests.

  It neither touches the database nor needs a credential, so a paused or
  restarting database never makes Fly restart a healthy machine. The owner's
  view of source freshness lives at `/health`.
  """
  use OverlanderWeb, :controller

  def show(conn, _params), do: text(conn, "ok")
end
