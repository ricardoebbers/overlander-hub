defmodule Overlander.Contracts.TripExamplesTest do
  @moduledoc """
  Contract test: every trip export in contracts/examples/trip/valid must pass
  the schema and import, and every one in .../invalid must be refused by both
  with nothing stored. Only the server reads trip exports; the hub does not.
  """
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Contracts.Trip, as: TripContract
  alias Overlander.Trips

  @root Path.expand("../../../../contracts/examples/trip", __DIR__)

  setup do
    {owner, _} = owner_fixture()
    %{scope: Scope.for_user(owner)}
  end

  for kind <- ~w(valid invalid), file <- Path.wildcard(Path.join([@root, kind, "*.json"])) do
    @external_resource file
    @file_path file
    @kind kind

    test "#{kind}: #{Path.basename(file, ".json")}", %{scope: scope} do
      export = @file_path |> File.read!() |> JSON.decode!()

      case @kind do
        "valid" ->
          assert {:ok, _} = TripContract.validate(export)
          assert {:ok, trip} = Trips.import_trip(scope, export)
          # What the server writes back is itself a valid export.
          assert {:ok, _} = TripContract.validate(Trips.export_trip(trip))

        "invalid" ->
          assert {:error, [_ | _]} = TripContract.validate(export)
          assert {:error, [_ | _]} = Trips.import_trip(scope, export)
          assert Trips.list_trips(scope) == []
      end
    end
  end

  test "the corpus is not empty" do
    assert length(Path.wildcard(Path.join([@root, "valid", "*.json"]))) >= 3
    assert length(Path.wildcard(Path.join([@root, "invalid", "*.json"]))) >= 10
  end
end
