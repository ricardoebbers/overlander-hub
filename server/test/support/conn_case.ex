defmodule OverlanderWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use OverlanderWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint OverlanderWeb.Endpoint

      use OverlanderWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import OverlanderWeb.ConnCase
      import Overlander.AccountsFixtures
    end
  end

  setup tags do
    Overlander.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc "Signs `user` in on `conn` with a real session row."
  def log_in(conn, user) do
    token = Overlander.Accounts.create_session(user)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  @doc "Setup helper: signs in a fresh owner."
  def log_in_owner(%{conn: conn}) do
    {owner, auth} = Overlander.AccountsFixtures.owner_fixture()
    %{conn: log_in(conn, owner), owner: owner, owner_auth: auth}
  end
end
