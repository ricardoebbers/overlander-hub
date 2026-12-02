defmodule Hub.ContractExamplesTest do
  @moduledoc """
  Contract test: the hub must accept every envelope in
  contracts/examples/message/valid and reject every one in .../invalid.
  The server runs the same corpus, so both sides agree on the same bytes.
  """
  use ExUnit.Case, async: true

  alias Hub.Message

  @root Path.expand("../../../contracts/examples/message", __DIR__)

  for kind <- ~w(valid invalid), file <- Path.wildcard(Path.join([@root, kind, "*.json"])) do
    @external_resource file
    @file_path file
    @kind kind

    test "#{kind}: #{Path.basename(file, ".json")}" do
      envelope = @file_path |> File.read!() |> Jason.decode!()

      case @kind do
        "valid" ->
          assert {:ok, _} = Message.validate(envelope)
          # What the hub sends must decode to the same envelope on the other side.
          assert envelope |> Message.encode!() |> Jason.decode!() == envelope

        "invalid" ->
          assert {:error, _} = Message.validate(envelope)
      end
    end
  end

  test "the corpus is not empty" do
    assert length(Path.wildcard(Path.join([@root, "valid", "*.json"]))) >= 5
    assert length(Path.wildcard(Path.join([@root, "invalid", "*.json"]))) >= 10
  end
end
