defmodule OverlanderWeb.AuthLiveTest do
  use OverlanderWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Overlander.Accounts
  alias Overlander.Accounts.Scope
  alias Overlander.FakeAuthenticator

  # Follows the LiveView redirect to the session handoff and returns the signed-in conn.
  defp follow_handoff(conn, {:error, {:redirect, %{to: "/session/new?" <> _ = to}}}) do
    conn = get(conn, to)
    assert redirected_to(conn) == ~p"/"
    recycle(conn)
  end

  describe "invite page" do
    test "creates the person and signs them in", %{conn: conn} do
      {:ok, raw, _} = Accounts.create_owner_invite()
      {:ok, view, _html} = live(conn, ~p"/invite/#{raw}")

      view |> form("#invite-form", person: %{name: "Ana", label: "iPhone"}) |> render_submit()
      assert_push_event(view, "passkey:create", %{options: options})
      {_auth, response} = FakeAuthenticator.create(FakeAuthenticator.new(), options)

      conn = follow_handoff(conn, render_hook(view, "passkey:created", response))

      assert get(conn, ~p"/") |> html_response(200) =~ "Olá, Ana"
      assert {:error, :used} = Accounts.fetch_invite(raw)
    end

    test "asks for a name", %{conn: conn} do
      {:ok, raw, _} = Accounts.create_owner_invite()
      {:ok, view, _} = live(conn, ~p"/invite/#{raw}")

      html = view |> form("#invite-form", person: %{name: "  "}) |> render_submit()
      assert html =~ "Escreva seu nome."
    end

    test "explains a dead link", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/invite/not-a-real-token")
      assert html =~ "Convite inválido."
    end

    test "shows the browser's refusal", %{conn: conn} do
      {:ok, raw, _} = Accounts.create_owner_invite()
      {:ok, view, _} = live(conn, ~p"/invite/#{raw}")
      view |> form("#invite-form", person: %{name: "Ana"}) |> render_submit()

      assert render_hook(view, "passkey:failed", %{"name" => "NotAllowedError"}) =~
               "Cancelado ou sem resposta"
    end
  end

  describe "login page" do
    test "signs in with a passkey", %{conn: conn} do
      {owner, auth} = owner_fixture("Bia")
      {:ok, view, _} = live(conn, ~p"/sign-in")

      view |> element("#login-button") |> render_click()
      assert_push_event(view, "passkey:get", %{options: options})
      {_auth, response} = FakeAuthenticator.get(auth, options)

      conn = follow_handoff(conn, render_hook(view, "passkey:asserted", response))
      assert get(conn, ~p"/account") |> html_response(200) =~ owner.name
    end

    test "rejects an answer without a challenge", %{conn: conn} do
      {_owner, auth} = owner_fixture()
      {:ok, view, _} = live(conn, ~p"/sign-in")

      {_auth, response} =
        FakeAuthenticator.get(auth, %{"challenge" => "eA", "rpId" => "localhost"})

      assert render_hook(view, "passkey:asserted", response) =~ "Comece de novo"
    end

    test "a stale handoff link does nothing", %{conn: conn} do
      conn = get(conn, ~p"/session/new?t=garbage")
      assert redirected_to(conn) == ~p"/sign-in"
    end

    test "the browser tab names the page and the app", %{conn: conn} do
      title =
        conn
        |> get(~p"/sign-in")
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("title")
        |> LazyHTML.text()

      assert title == "Entrar · Overlander"
    end

    test "signed-in visitors skip it", %{conn: conn} do
      {owner, _} = owner_fixture()
      assert {:error, {:redirect, %{to: "/"}}} = live(log_in(conn, owner), ~p"/sign-in")
    end
  end

  describe "guards" do
    test "anonymous visitors go to sign-in", %{conn: conn} do
      for path <- [~p"/", ~p"/account", ~p"/health", ~p"/people"] do
        assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, path)
      end
    end

    test "readers stay out of owner pages", %{conn: conn} do
      {owner, _} = owner_fixture()
      {reader, _} = reader_fixture(owner)
      conn = log_in(conn, reader)

      assert {:ok, _, _} = live(conn, ~p"/account")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/people")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/health")
    end

    test "each person is offered only the pages they can open", %{conn: conn} do
      {owner, _} = owner_fixture()
      {reader, _} = reader_fixture(owner)

      {:ok, view, _} = live(log_in(conn, owner), ~p"/account")

      for path <- ~w(/ /health /alerts /trips /people /account) do
        assert has_element?(view, "nav a[href='#{path}']")
      end

      assert has_element?(view, "#account a[href='/people']")

      {:ok, view, _} = live(log_in(conn, reader), ~p"/account")
      assert has_element?(view, "nav a[href='/']")
      assert has_element?(view, "nav a[href='/account']")

      for path <- ~w(/health /alerts /trips /people) do
        refute has_element?(view, "a[href='#{path}']")
      end
    end

    test "logging out ends the session", %{conn: conn} do
      {owner, _} = owner_fixture()
      conn = conn |> log_in(owner) |> delete(~p"/session")
      assert redirected_to(conn) == ~p"/sign-in"

      assert {:error, {:redirect, %{to: "/sign-in"}}} = live(recycle(conn), ~p"/")
    end
  end

  describe "people page" do
    setup :log_in_owner

    test "creates an invite link and lists it", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/people")

      html =
        view
        |> form("#invite-form", invite: %{template: "esposa", name_hint: "Carla"})
        |> render_submit()

      assert html =~ "/invite/"
      assert has_element?(view, "#open-invites", "Carla")
    end

    test "suspends and reactivates a reader", %{conn: conn, owner: owner} do
      {reader, _} = reader_fixture(owner, "amigo", "Duda")
      {:ok, view, _} = live(conn, ~p"/people")

      view |> element("#person-#{reader.id} button", "Suspender") |> render_click()
      assert has_element?(view, ~s(#person-#{reader.id}[data-status="suspended"]))

      view |> element("#person-#{reader.id} button", "Reativar") |> render_click()
      assert has_element?(view, ~s(#person-#{reader.id}[data-status="active"]))
    end

    test "edits an access profile", %{conn: conn, owner: owner} do
      {reader, _} = reader_fixture(owner, "amigo", "Eva")
      {:ok, view, _} = live(conn, ~p"/people")

      view |> element("#person-#{reader.id} button", "Perfil") |> render_click()

      view
      |> form("#profile-form", profile: %{can_live_video: "true"})
      |> render_submit()

      assert Accounts.get_user!(Scope.for_user(owner), reader.id).can_live_video
    end
  end
end
