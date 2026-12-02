defmodule Overlander.AccountsFixtures do
  @moduledoc "People with working passkeys, made through the real invite path."

  alias Overlander.Accounts
  alias Overlander.Accounts.{Scope, WebAuthn}
  alias Overlander.FakeAuthenticator

  @doc "Registers a person through an invite. Returns `{user, authenticator}`."
  def register_via_invite(raw, name) do
    {:ok, invite} = Accounts.fetch_invite(raw)
    identity = Accounts.invite_identity(invite, name)
    {challenge, options} = WebAuthn.registration_options(identity.handle, identity.name)
    {auth, response} = FakeAuthenticator.create(FakeAuthenticator.new(), options)

    {:ok, user, _session} =
      Accounts.register_with_invite(raw, identity, challenge, response, "Teste")

    {user, auth}
  end

  @doc "The owner, made through the first-run invite."
  def owner_fixture(name \\ "Dono") do
    {:ok, raw, _} = Accounts.create_owner_invite()
    register_via_invite(raw, name)
  end

  @doc "A reader invited by `owner` with a template."
  def reader_fixture(owner, template \\ "amigo", name \\ "Leitor") do
    {:ok, raw, _} = Accounts.create_reader_invite(Scope.for_user(owner), %{template: template})
    register_via_invite(raw, name)
  end
end
