defmodule Overlander.Contracts.RestartExamplesTest do
  @moduledoc """
  Contract test: the server must accept every restart request and reply in
  contracts/examples/restart*/valid and reject every one in .../invalid. The
  hub runs the same corpus (`hub/test/hub/restart_test.exs`).
  """
  use ExUnit.Case, async: true

  alias Overlander.Contracts.Restart

  @root Path.expand("../../../../contracts/examples", __DIR__)

  for {dir, fun} <- [{"restart", :validate_request}, {"restart-reply", :validate_reply}],
      kind <- ~w(valid invalid),
      file <- Path.wildcard(Path.join([@root, dir, kind, "*.json"])) do
    @external_resource file
    @file_path file
    @kind kind
    @fun fun

    test "#{dir} #{kind}: #{Path.basename(file, ".json")}" do
      data = @file_path |> File.read!() |> JSON.decode!()

      case @kind do
        "valid" -> assert :ok = apply(Restart, @fun, [data])
        "invalid" -> assert {:error, _} = apply(Restart, @fun, [data])
      end
    end
  end

  test "every request the server builds keeps to the contract" do
    targets = Enum.map(Overlander.Health.tile_sources(), &Overlander.Health.restart_target/1)
    assert "uplink" in targets

    for target <- targets, target != nil do
      assert {:ok, request} = Restart.request(Ecto.UUID.generate(), target)
      assert :ok = Restart.validate_request(request)
    end
  end

  test "the corpus is not empty" do
    for dir <- ~w(restart restart-reply) do
      assert length(Path.wildcard(Path.join([@root, dir, "valid", "*.json"]))) >= 3
      assert length(Path.wildcard(Path.join([@root, dir, "invalid", "*.json"]))) >= 6
    end
  end
end
