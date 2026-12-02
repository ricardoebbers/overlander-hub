defmodule Overlander.Contracts.ExamplesTest do
  @moduledoc """
  Contract test: the server must accept every envelope in
  contracts/examples/message/valid and reject every one in .../invalid.
  The hub runs the same corpus, so both sides agree on the same bytes.
  """
  use Overlander.DataCase, async: true

  alias Overlander.Contracts.Message
  alias Overlander.Telemetry

  @root Path.expand("../../../../contracts/examples/message", __DIR__)

  for kind <- ~w(valid invalid), file <- Path.wildcard(Path.join([@root, kind, "*.json"])) do
    @external_resource file
    @file_path file
    @kind kind

    test "#{kind}: #{Path.basename(file, ".json")}" do
      envelope = @file_path |> File.read!() |> JSON.decode!()
      topic = "overlander/v1/#{envelope["device"]}/#{envelope["source"]}"

      case @kind do
        "valid" ->
          assert {:ok, _} = Message.validate(envelope)
          assert {:ok, :inserted, _} = Telemetry.ingest_mqtt(topic, JSON.encode!(envelope))

        "invalid" ->
          assert {:error, _} = Message.validate(envelope)
          assert {:error, _} = Telemetry.ingest_mqtt(topic, JSON.encode!(envelope))
      end
    end
  end

  test "the corpus is not empty" do
    assert length(Path.wildcard(Path.join([@root, "valid", "*.json"]))) >= 5
    assert length(Path.wildcard(Path.join([@root, "invalid", "*.json"]))) >= 10
  end
end
