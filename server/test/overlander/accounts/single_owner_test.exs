defmodule Overlander.Accounts.SingleOwnerTest do
  # Not async: the trip's single owner is checked when a transaction commits,
  # which never happens inside the sandbox, so this test commits outside it
  # and removes what it made.
  use Overlander.DataCase, async: false

  # Postgrex logs each failed commit and reopens that connection.
  @moduletag :capture_log

  alias Ecto.Adapters.SQL.Sandbox
  alias Overlander.Accounts
  alias Overlander.Accounts.{Invite, User, WebAuthn}
  alias Overlander.FakeAuthenticator

  setup do
    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(from u in User, where: u.role == "owner")
        Repo.delete_all(from i in Invite, where: i.role == "owner")
      end)
    end)
  end

  test "two owner invites redeemed at the same time make one owner; the other is refused" do
    [first, second] =
      for _ <- 1..2 do
        {:ok, raw, _invite} = unboxed(&Accounts.create_owner_invite/0)
        raw
      end

    results =
      [{first, "Pessoa Teste"}, {second, "Outra Pessoa"}]
      |> Enum.map(fn {raw, name} ->
        Task.async(fn -> unboxed(fn -> redeem(raw, name) end) end)
      end)
      |> Task.await_many()

    assert [{:error, :owner_exists}, {:ok, %User{role: "owner"}, _session}] = Enum.sort(results)

    assert unboxed(fn -> Repo.aggregate(from(u in User, where: u.role == "owner"), :count) end) ==
             1
  end

  test "an owner invite redeemed once the trip has an owner is refused" do
    [first, second] =
      for _ <- 1..2 do
        {:ok, raw, _invite} = unboxed(&Accounts.create_owner_invite/0)
        raw
      end

    assert {:ok, %User{role: "owner"}, _session} =
             unboxed(fn -> redeem(first, "Pessoa Teste") end)

    assert unboxed(fn -> redeem(second, "Outra Pessoa") end) == {:error, :owner_exists}
    # Nothing of the refused redemption is kept: its invite can still be read.
    assert {:ok, _invite} = unboxed(fn -> Accounts.fetch_invite(second) end)
  end

  defp redeem(raw, name) do
    {:ok, invite} = Accounts.fetch_invite(raw)
    identity = Accounts.invite_identity(invite, name)
    {challenge, options} = WebAuthn.registration_options(identity.handle, identity.name)
    {_auth, response} = FakeAuthenticator.create(FakeAuthenticator.new(), options)
    Accounts.register_with_invite(raw, identity, challenge, response, "Teste")
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)
end
