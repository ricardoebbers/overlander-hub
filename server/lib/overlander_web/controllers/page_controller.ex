defmodule OverlanderWeb.PageController do
  use OverlanderWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
