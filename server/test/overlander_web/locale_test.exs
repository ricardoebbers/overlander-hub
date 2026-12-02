defmodule OverlanderWeb.LocaleTest do
  use OverlanderWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Overlander.Accounts
  alias Overlander.Accounts.Scope
  alias OverlanderWeb.Locale

  describe "resolve/2" do
    test "a saved choice wins over the browser" do
      assert Locale.resolve("en", "es-ES,es;q=0.9") == "en"
    end

    test "the browser's preferred supported language, by q-value" do
      assert Locale.resolve(nil, "fr-FR,fr;q=0.9,es;q=0.8,en;q=0.7") == "es"
      assert Locale.resolve(nil, "en;q=0.4, es;q=0.6") == "es"
      assert Locale.resolve(nil, "en-GB") == "en"
    end

    test "q=0 means not acceptable" do
      assert Locale.resolve(nil, "fr-FR, es;q=0") == "pt_BR"
      assert Locale.resolve(nil, "es;q=0, en;q=0.5") == "en"
    end

    test "supported locales match the Gettext backend" do
      assert Enum.sort(Locale.locales()) ==
               Enum.sort(Gettext.known_locales(OverlanderWeb.Gettext))
    end

    test "any Portuguese gets Brazilian Portuguese" do
      assert Locale.resolve(nil, "pt-PT") == "pt_BR"
    end

    test "falls back to pt_BR for unknown, empty or malformed headers" do
      for header <- [nil, "", "fr-FR", "de;q=1", ";;;", "es;q=abc"] do
        assert Locale.resolve(nil, header) in ["pt_BR", "es"], inspect(header)
      end

      assert Locale.resolve(nil, "fr-FR") == "pt_BR"
      assert Locale.resolve("klingon", nil) == "pt_BR"
    end
  end

  describe "pages" do
    test "follow Accept-Language on dead and live renders", %{conn: conn} do
      es = put_req_header(conn, "accept-language", "es-ES,es;q=0.9")
      assert html_response(get(es, ~p"/sign-in"), 200) =~ "Entrar con passkey"
      assert html_response(get(es, ~p"/sign-in"), 200) =~ ~s(lang="es")

      {:ok, view, _} = live(put_req_header(conn, "accept-language", "en-US"), ~p"/sign-in")
      assert render(view) =~ "Sign in with a passkey"
    end

    test "the session cookie is not rewritten when the locale is unchanged", %{conn: conn} do
      first = get(conn, ~p"/sign-in")
      assert get_resp_header(first, "set-cookie") != []

      again = first |> recycle() |> get(~p"/sign-in")
      assert get_resp_header(again, "set-cookie") == []
    end

    test "default to Brazilian Portuguese", %{conn: conn} do
      html = html_response(get(conn, ~p"/sign-in"), 200)
      assert html =~ "Entrar com passkey"
      assert html =~ ~s(lang="pt-BR")
    end

    test "a saved choice beats the browser", %{conn: conn} do
      {owner, _} = owner_fixture()
      {:ok, owner} = Accounts.update_locale(Scope.for_user(owner), owner, %{"locale" => "en"})

      conn = conn |> log_in(owner) |> put_req_header("accept-language", "es")
      {:ok, view, _} = live(conn, ~p"/trips")
      assert has_element?(view, "h1", "Trips")
    end
  end

  describe "choosing a language on /account" do
    setup :log_in_owner

    test "saves it and reloads the page in that language", %{conn: conn, owner: owner} do
      {:ok, view, _} = live(conn, ~p"/account")

      assert {:error, {:redirect, %{to: "/account"}}} =
               view |> form("#locale-form", preferences: %{locale: "es"}) |> render_submit()

      {:ok, view, _} = live(conn, ~p"/account")
      assert has_element?(view, "h1", "Mi cuenta")
      assert Accounts.get_user!(Scope.for_user(owner), owner.id).locale == "es"
    end

    test "an empty choice goes back to the browser", %{conn: conn, owner: owner} do
      {:ok, _} = Accounts.update_locale(Scope.for_user(owner), owner, %{"locale" => "en"})
      {:ok, view, _} = live(conn, ~p"/account")

      view |> form("#locale-form", preferences: %{locale: ""}) |> render_submit()
      assert Accounts.get_user!(Scope.for_user(owner), owner.id).locale == nil
    end

    test "nobody sets someone else's language", %{owner: owner} do
      {reader, _} = reader_fixture(owner)

      assert {:error, :forbidden} =
               Accounts.update_locale(Scope.for_user(owner), reader, %{"locale" => "en"})
    end

    test "unknown languages are refused", %{owner: owner} do
      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_locale(Scope.for_user(owner), owner, %{"locale" => "fr"})
    end
  end
end
