defmodule Overlander.AccountsTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures

  alias Overlander.Accounts
  alias Overlander.Accounts.{Invite, Passkey, Scope, User, WebAuthn}
  alias Overlander.FakeAuthenticator

  defp sign_in(auth, opts \\ []) do
    {challenge, options} = WebAuthn.authentication_options()
    {auth, response} = FakeAuthenticator.get(auth, options, opts)
    {auth, Accounts.sign_in_with_passkey(challenge, response)}
  end

  describe "first run" do
    test "the owner invite works once, then is refused" do
      assert {owner, _auth} = owner_fixture("Ana")
      assert owner.role == "owner"
      assert owner.can_live_video and owner.location_precision == "exact"
      assert {:error, :owner_exists} = Accounts.create_owner_invite()
    end
  end

  describe "invites" do
    setup do
      {owner, _} = owner_fixture()
      %{owner: owner, scope: Scope.for_user(owner)}
    end

    test "only the owner invites", %{owner: owner, scope: scope} do
      {reader, _} = reader_fixture(owner)
      assert {:error, :forbidden} = Accounts.create_reader_invite(Scope.for_user(reader), %{})
      assert {:ok, _raw, %Invite{role: "reader"}} = Accounts.create_reader_invite(scope, %{})
    end

    test "templates set the access profile (NT-05)", %{owner: owner} do
      {esposa, _} = reader_fixture(owner, "esposa", "E")
      {amigo, _} = reader_fixture(owner, "amigo", "A")

      assert %User{location_precision: "exact", location_delay: "live", can_live_video: true} =
               esposa

      assert %User{
               location_precision: "city",
               location_delay: "end_of_day",
               can_live_video: false
             } = amigo
    end

    test "a link is single use", %{scope: scope} do
      {:ok, raw, _} = Accounts.create_reader_invite(scope, %{})
      register_via_invite(raw, "Primeira")

      assert {:error, :used} = Accounts.fetch_invite(raw)
      assert_raise MatchError, fn -> register_via_invite(raw, "Segunda") end
    end

    test "unknown, expired and revoked links", %{scope: scope} do
      assert {:error, :not_found} = Accounts.fetch_invite("nope")

      {:ok, raw, invite} = Accounts.create_reader_invite(scope, %{})
      invite |> Ecto.Changeset.change(expires_at: ~U[2020-01-01 00:00:00Z]) |> Repo.update!()
      assert {:error, :expired} = Accounts.fetch_invite(raw)

      {:ok, raw2, invite2} = Accounts.create_reader_invite(scope, %{})
      {:ok, _} = Accounts.revoke_invite(scope, invite2)
      assert {:error, :used} = Accounts.fetch_invite(raw2)
      assert Accounts.list_open_invites(scope) == []
    end

    test "the invite is not burned when the passkey check fails", %{scope: scope} do
      {:ok, raw, invite} = Accounts.create_reader_invite(scope, %{})
      identity = Accounts.invite_identity(invite, "X")
      {challenge, options} = WebAuthn.registration_options(identity.handle, "X")

      {_auth, response} =
        FakeAuthenticator.create(FakeAuthenticator.new(), options, origin: "https://evil.example")

      assert {:error, _} = Accounts.register_with_invite(raw, identity, challenge, response, "L")
      assert {:ok, _} = Accounts.fetch_invite(raw)
      assert Repo.aggregate(User, :count) == 1
    end

    test "a device invite adds a passkey to the same person", %{owner: owner, scope: scope} do
      {reader, _old_auth} = reader_fixture(owner)
      {:ok, raw, _} = Accounts.create_device_invite(scope, reader)

      {again, new_auth} = register_via_invite(raw, "ignored")

      assert again.id == reader.id
      assert length(Accounts.list_passkeys(reader)) == 2
      assert {_, {:ok, %User{id: id}, _}} = sign_in(new_auth)
      assert id == reader.id
    end
  end

  describe "sign-in" do
    setup do
      {owner, auth} = owner_fixture()
      %{owner: owner, auth: auth}
    end

    test "a valid passkey gives a session", %{owner: owner, auth: auth} do
      assert {_auth, {:ok, %User{id: id}, token}} = sign_in(auth)
      assert id == owner.id
      assert Accounts.get_user_by_session(token).id == owner.id
      assert %Passkey{last_used_at: %DateTime{}} = hd(Accounts.list_passkeys(owner))
    end

    test "a signature over another challenge is refused", %{auth: auth} do
      assert {_, {:error, _}} = sign_in(auth, challenge: "c29tZXRoaW5nLWVsc2U")
    end

    test "another origin is refused", %{auth: auth} do
      assert {_, {:error, _}} = sign_in(auth, origin: "https://evil.example")
    end

    test "an unknown credential is refused", %{auth: auth} do
      assert {_, {:error, :unknown_passkey}} = sign_in(auth, credential_id: "unknown-credential")
    end

    test "a user handle of someone else is refused", %{auth: auth} do
      assert {_, {:error, :user_handle_mismatch}} = sign_in(auth, user_handle: "c29tZW9uZQ")
    end

    test "a counter that goes backwards is refused", %{owner: owner, auth: auth} do
      [passkey] = Accounts.list_passkeys(owner)
      passkey |> Ecto.Changeset.change(sign_count: 10) |> Repo.update!()

      assert {_, {:error, :sign_count_did_not_increase}} = sign_in(auth, sign_count: 5)
      assert {_, {:ok, _, _}} = sign_in(auth, sign_count: 11)
    end

    test "a suspended reader cannot sign in and loses open sessions", %{owner: owner} do
      {reader, reader_auth} = reader_fixture(owner)
      {_, {:ok, _, token}} = sign_in(reader_auth)

      {:ok, _} = Accounts.suspend_user(Scope.for_user(owner), reader)

      assert Accounts.get_user_by_session(token) == nil
      assert {_, {:error, :user_not_active}} = sign_in(reader_auth)

      {:ok, _} = Accounts.reactivate_user(Scope.for_user(owner), reader)
      assert {_, {:ok, _, _}} = sign_in(reader_auth)
    end
  end

  describe "people management" do
    setup do
      {owner, _} = owner_fixture()
      {reader, _} = reader_fixture(owner)
      %{owner: owner, reader: reader, scope: Scope.for_user(owner)}
    end

    test "the owner cannot be suspended or removed", %{owner: owner, scope: scope} do
      assert {:error, :cannot_change_owner} = Accounts.suspend_user(scope, owner)
      assert {:error, :cannot_change_owner} = Accounts.delete_user(scope, owner)
    end

    test "readers cannot manage people", %{reader: reader, owner: owner} do
      rscope = Scope.for_user(reader)
      assert Accounts.list_users(rscope) == []
      assert {:error, :forbidden} = Accounts.suspend_user(rscope, owner)
      assert {:error, :forbidden} = Accounts.update_profile(rscope, reader, %{can_chat: true})
    end

    test "removing a reader removes their passkeys", %{reader: reader, scope: scope} do
      {:ok, _} = Accounts.delete_user(scope, reader)
      assert Accounts.list_passkeys(reader) == []
      assert Repo.get(User, reader.id) == nil
    end

    test "profile edits are validated", %{reader: reader, scope: scope} do
      assert {:ok, %User{can_live_video: true}} =
               Accounts.update_profile(scope, reader, %{can_live_video: true})

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_profile(scope, reader, %{location_delay: "never"})
    end

    test "a person may rename themself but not others", %{reader: reader, owner: owner} do
      rscope = Scope.for_user(reader)

      assert {:ok, %User{name: "Novo"}} =
               Accounts.update_name(rscope, reader, %{"name" => " Novo "})

      assert {:error, :forbidden} = Accounts.update_name(rscope, owner, %{"name" => "X"})
    end

    test "clearing one's name is a form error, not a crash", %{reader: reader} do
      assert {:error, cs} = Accounts.update_name(Scope.for_user(reader), reader, %{"name" => ""})
      assert %{name: [_]} = errors_on(cs)
    end

    test "the last passkey cannot be removed", %{reader: reader} do
      rscope = Scope.for_user(reader)
      [only] = Accounts.list_passkeys(reader)
      assert {:error, :last_passkey} = Accounts.delete_passkey(rscope, only)
    end

    test "a reader cannot touch someone else's passkey", %{reader: reader, owner: owner} do
      [owners] = Accounts.list_passkeys(owner)
      assert Accounts.get_passkey(Scope.for_user(reader), owners.id) == nil
    end
  end
end
