defmodule Overlander.Contracts.MessageTest do
  use ExUnit.Case, async: true

  import Overlander.EnvelopeFixtures

  alias Overlander.Contracts.Message

  test "accepts a well-formed envelope" do
    assert {:ok, _} = Message.validate(envelope())
  end

  for field <- ~w(v source device stream ts seq type data) do
    test "rejects an envelope without #{field}" do
      assert {:error, %{}} = Message.validate(Map.delete(envelope(), unquote(field)))
    end
  end

  test "rejects an unknown source" do
    assert {:error, _} = Message.validate(envelope(%{"source" => "toaster"}))
  end

  test "rejects a timestamp that is not UTC" do
    assert {:error, _} = Message.validate(envelope(%{"ts" => "2026-01-01T09:00:00-03:00"}))
  end

  test "rejects a timestamp that is not a date" do
    assert {:error, _} = Message.validate(envelope(%{"ts" => "yesterdayZ"}))
  end

  test "rejects extra top-level keys" do
    assert {:error, _} = Message.validate(envelope(%{"extra" => 1}))
  end

  test "rejects a negative sequence" do
    assert {:error, _} = Message.validate(envelope(%{"seq" => -1}))
  end

  test "rejects a value that is not a map" do
    assert {:error, _} = Message.validate(["not", "a", "map"])
  end

  test "exposes the contract's sources" do
    assert "obd" in Message.sources()
    assert "hub" in Message.sources()
  end
end
