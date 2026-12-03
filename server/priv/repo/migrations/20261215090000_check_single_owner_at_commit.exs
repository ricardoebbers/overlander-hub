defmodule Overlander.Repo.Migrations.CheckSingleOwnerAtCommit do
  use Ecto.Migration

  # Still at most one owner, but checked when the transaction commits instead
  # of at the insert (#228). A unique index makes a second insert wait for the
  # transaction holding the first owner, and every test makes an owner in a
  # transaction that never commits, so tests waited on one another. A deferred
  # check does not wait: two owner invites redeemed at the same time still end
  # with one owner, the second commit fails (Overlander.Accounts.accept_invite/4).
  def change do
    drop unique_index(:users, [:role], where: "role = 'owner'", name: :users_single_owner)

    create constraint(:users, :users_single_owner,
             exclude: "btree (role WITH =) WHERE (role = 'owner') DEFERRABLE INITIALLY DEFERRED"
           )
  end
end
