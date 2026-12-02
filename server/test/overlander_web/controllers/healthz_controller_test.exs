defmodule OverlanderWeb.HealthzControllerTest do
  use OverlanderWeb.ConnCase, async: true

  test "answers 200 without a session or any credential", %{conn: conn} do
    conn = get(conn, ~p"/healthz")

    assert text_response(conn, 200) == "ok"
  end

  test "ignores the browser pipeline: no session cookie, no locale redirect", %{conn: conn} do
    conn = get(conn, ~p"/healthz")

    assert conn.status == 200
    refute Map.has_key?(conn.resp_cookies, "_overlander_key")
  end
end
