defmodule OverlanderWeb.TripLive.ShareTest do
  # Not async: the fake Nominatim and the fake short-link host change shared
  # config, and the search cache outlives each test: these search their own
  # words. Every link here is made up, its places named "Teste" and at sea.
  use OverlanderWeb.ConnCase, async: false

  import Overlander.TripsFixtures
  import Phoenix.LiveViewTest

  alias Overlander.Accounts.Scope
  alias Overlander.{FakeAuthenticator, FakeNominatim, FakeShortLink}
  alias Overlander.Trips

  @full "https://www.google.com/maps/dir/Ilha+Partilha+Teste/-31,-21/@-31,-21,8z"
  @short "https://maps.app.goo.gl/FakeShare105?g_st=ic"

  setup do
    {owner, auth} = owner_fixture()
    scope = Scope.for_user(owner)
    first = trip_fixture(scope, %{name: "Viagem Primeira Teste"})
    {:ok, _} = Trips.add_day(scope, first)
    second = trip_fixture(scope, %{name: "Viagem Segunda Teste"})
    {:ok, _} = Trips.add_day(scope, second)
    {:ok, day} = Trips.add_day(scope, second, %{title: "Dia escolhido"})

    FakeNominatim.start!(fn
      "Ilha Partilha Teste" ->
        {200, Jason.encode!([FakeNominatim.place("Ilha Partilha, Oceano", "-30.5", "-20.25")])}

      _ ->
        {200, "[]"}
    end)

    FakeShortLink.start!(fn "/FakeShare105" -> FakeShortLink.redirect(@full) end)

    %{owner: owner, auth: auth, scope: scope, first: first, second: second, day: day}
  end

  defp share_path(url), do: ~p"/trips/share?#{[url: url]}"

  defp legs(scope, trip), do: Enum.flat_map(Trips.get_trip(scope, trip.id).days, & &1.legs)

  test "the owner sees the shared link's stops and saves them to the trip and day they choose",
       %{conn: conn, owner: owner, scope: scope, first: first, second: second, day: day} do
    {:ok, view, _} = live(log_in(conn, owner), share_path(@short))
    # Names are looked up one per second.
    render_async(view, 5_000)
    assert_received {:short_link_request, "/FakeShare105", _}

    assert has_element?(view, ~s(#share-link-leg_name[value="Ilha Partilha Teste → -31,-21"]))
    assert has_element?(view, ~s(#share-link-stop-0_coordinates[value="-30.5, -20.25"]))
    assert has_element?(view, "#share-link-found-0", "Ilha Partilha, Oceano")
    assert has_element?(view, ~s(#share-link-stop-1_coordinates[value="-31.0, -21.0"]))
    assert has_element?(view, "#share-pick option", "Viagem Primeira Teste")

    view
    |> form("#share-pick", pick: %{trip_id: second.id})
    |> render_change()

    view
    |> form("#share-pick", pick: %{trip_id: second.id, day_id: day.id})
    |> render_change()

    assert has_element?(
             view,
             ~s(#share-pick option[value="#{day.id}"][selected]),
             "Dia escolhido"
           )

    view |> form("#share-link-preview") |> render_submit()

    assert_redirect(view, ~p"/trips/#{second.id}")
    assert legs(scope, first) == []

    assert [%{name: "Ilha Partilha Teste → -31,-21", day_id: day_id, stops: stops}] =
             legs(scope, second)

    assert day_id == day.id

    assert Enum.map(stops, &{&1.name, &1.kind}) == [
             {"Ilha Partilha Teste", "start"},
             {"-31,-21", "end"}
           ]
  end

  test "a reader is sent home and nothing of the trip or the link is read", %{
    conn: conn,
    owner: owner
  } do
    {reader, _} = reader_fixture(owner)
    conn = log_in(conn, reader)

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, share_path(@short))
    refute conn |> get(share_path(@short)) |> response(302) =~ "Viagem"
    refute_received {:short_link_request, _, _}
  end

  test "signed out, the owner signs in with the passkey and comes back to the same shared link",
       %{conn: conn, auth: auth} do
    path = share_path(@short)
    conn = get(conn, path)
    assert redirected_to(conn) == ~p"/sign-in"
    refute response(conn, 302) =~ "Viagem"
    refute_received {:short_link_request, _, _}

    conn = recycle(conn)
    {:ok, login, _} = live(conn, ~p"/sign-in")
    login |> element("#login-button") |> render_click()
    assert_push_event(login, "passkey:get", %{options: options})
    {_auth, response} = FakeAuthenticator.get(auth, options)

    assert {:error, {:redirect, %{to: "/session/new?" <> _ = handoff}}} =
             render_hook(login, "passkey:asserted", response)

    conn = get(conn, handoff)
    assert redirected_to(conn) == path

    {:ok, view, _} = live(recycle(conn), path)
    render_async(view, 5_000)
    assert has_element?(view, "#share-link-preview")
  end

  test "an ordinary sign-in still goes home", %{conn: conn, auth: auth} do
    {:ok, login, _} = live(conn, ~p"/sign-in")
    login |> element("#login-button") |> render_click()
    assert_push_event(login, "passkey:get", %{options: options})
    {_auth, response} = FakeAuthenticator.get(auth, options)
    {:error, {:redirect, %{to: handoff}}} = render_hook(login, "passkey:asserted", response)

    assert conn |> get(handoff) |> redirected_to() == ~p"/"
  end

  test "every link the page takes is remembered across sign-in, in a cookie under 4 kB",
       %{conn: conn, owner: owner} do
    # The longest link the page takes: 2,400 bytes once URL-encoded, "!" being 3.
    prefix = "https://www.google.com/maps/dir/"

    longest =
      prefix <> String.duplicate("!", div(2_400 - byte_size(URI.encode_www_form(prefix)), 3))

    assert byte_size(URI.encode_www_form(longest)) in 2_398..2_400

    kept = get(conn, share_path(longest))
    assert get_session(kept, :user_return_to) == share_path(longest)
    assert byte_size(kept.resp_cookies["_overlander_key"].value) < 4_096

    {:ok, view, _} = live(log_in(build_conn(), owner), share_path(longest))
    refute has_element?(view, "#share-error")

    # One more "!" and the page refuses it, as the sign-in would not keep it.
    {:ok, view, _} = live(log_in(build_conn(), owner), share_path(longest <> "!!"))
    assert has_element?(view, "#share-error")

    # Longer is not remembered, and the cookie stays as it was.
    conn = get(conn, share_path(@short <> String.duplicate("a", 3_000)))
    assert redirected_to(conn) == ~p"/sign-in"
    assert get_session(conn, :user_return_to) == nil
  end

  test "a link that is not Google Maps, too long or not text is refused, and nothing is requested",
       %{conn: conn, owner: owner} do
    conn = log_in(conn, owner)

    {:ok, view, _} = live(conn, share_path("https://example.com/maps/dir/Ilha+Teste/Boia+Teste"))
    render_async(view, 1_000)
    assert has_element?(view, "#share-link-error", "Só links do Google Maps")

    {:ok, view, _} = live(conn, share_path(@short <> String.duplicate("a", 2_400)))
    assert has_element?(view, "#share-error", "Este link compartilhado")
    assert has_element?(view, ~s(#share-link-link[value=""]))

    {:ok, view, _} = live(conn, ~p"/trips/share?#{[url: [@short]]}")
    assert has_element?(view, "#share-error")

    refute_received {:short_link_request, _, _}
  end

  test "a day removed meanwhile is not swapped for another: the owner chooses again",
       %{conn: conn, owner: owner, scope: scope, second: second, day: day} do
    {:ok, view, _} = live(log_in(conn, owner), share_path(@short))
    render_async(view, 5_000)
    view |> form("#share-pick", pick: %{trip_id: second.id}) |> render_change()
    view |> form("#share-pick", pick: %{trip_id: second.id, day_id: day.id}) |> render_change()

    {:ok, _} = Trips.delete_item(scope, day)
    view |> form("#share-link-preview") |> render_submit()

    assert has_element?(view, "#flash-error", "Escolha o dia da viagem")
    assert has_element?(view, "#share-link-preview")
    refute has_element?(view, "#share-pick select[name='pick[day_id]'] option[selected]")
    assert legs(scope, second) == []

    # Nothing chosen: saving asks again and saves nothing.
    view |> form("#share-link-preview") |> render_submit()
    assert has_element?(view, "#share-link-preview")
    assert legs(scope, second) == []
  end

  test "without a trip there is nowhere to save to, and nothing is read",
       %{conn: conn, owner: owner, first: first, second: second} do
    Overlander.Repo.delete!(first)
    Overlander.Repo.delete!(second)

    {:ok, view, _} = live(log_in(conn, owner), share_path(@short))
    assert has_element?(view, "#share-no-trip a[href='/trips']")
    refute has_element?(view, "#share-link")
    refute_received {:short_link_request, _, _}
  end
end
