defmodule Overlander.Telemetry.IngestTokensTest do
  use Overlander.DataCase, async: true

  import Overlander.AccountsFixtures

  alias Overlander.Accounts.Scope
  alias Overlander.Telemetry.IngestToken
  alias Overlander.Telemetry.IngestTokens

  describe "create/2" do
    test "returns a 32-byte url-safe token once and stores only its SHA-256" do
      assert {:ok, raw, %IngestToken{} = token} = IngestTokens.create("Phone", "iphone")

      assert {:ok, bytes} = Base.url_decode64(raw, padding: false)
      assert byte_size(bytes) == 32
      assert token.token_hash == :crypto.hash(:sha256, raw)
      assert token.name == "Phone"
      assert token.device == "iphone"
      assert token.stream =~ ~r/^[a-z0-9]{8,32}$/
      assert is_nil(token.revoked_at)
      assert is_nil(token.last_used_at)

      stored = Repo.get!(IngestToken, token.id)
      refute stored.token_hash == raw
      refute inspect(stored) =~ Base.encode16(stored.token_hash)
    end

    test "every token gets its own secret and stream" do
      {:ok, raw_a, a} = IngestTokens.create("Phone", "iphone")
      {:ok, raw_b, b} = IngestTokens.create("Phone again", "iphone")

      refute raw_a == raw_b
      refute a.stream == b.stream
    end

    test "rejects a device id that breaks the contract pattern" do
      for device <- ["iPhone", "x", "-phone", "phone with space", String.duplicate("a", 33)] do
        assert {:error, changeset} = IngestTokens.create("Phone", device)
        assert %{device: [_]} = errors_on(changeset)
      end
    end

    test "requires a name" do
      assert {:error, changeset} = IngestTokens.create("  ", "iphone")
      assert %{name: [_]} = errors_on(changeset)
    end
  end

  describe "verify/1" do
    test "accepts the raw token and records when it was used" do
      {:ok, raw, token} = IngestTokens.create("Phone", "iphone")

      assert {:ok, %IngestToken{id: id, last_used_at: %DateTime{}}} = IngestTokens.verify(raw)
      assert id == token.id
      assert %DateTime{} = Repo.get!(IngestToken, token.id).last_used_at
    end

    test "rejects unknown, altered and malformed tokens" do
      {:ok, raw, _token} = IngestTokens.create("Phone", "iphone")

      assert :error = IngestTokens.verify(raw <> "x")
      assert :error = IngestTokens.verify(String.slice(raw, 1..-1//1))
      assert :error = IngestTokens.verify("")
      assert :error = IngestTokens.verify(nil)
      assert :error = IngestTokens.verify(String.duplicate("a", 10_000))
    end

    test "rejects a revoked token" do
      {:ok, raw, token} = IngestTokens.create("Phone", "iphone")

      assert {:ok, %IngestToken{revoked_at: %DateTime{}}} = IngestTokens.revoke(token)
      assert :error = IngestTokens.verify(raw)
    end
  end

  describe "revoke/1" do
    test "keeps the first revocation time and leaves other tokens working" do
      {:ok, _raw, token} = IngestTokens.create("Old phone", "iphone")
      {:ok, other_raw, _other} = IngestTokens.create("New phone", "iphone")

      {:ok, revoked} = IngestTokens.revoke(token)
      assert {:ok, again} = IngestTokens.revoke(revoked)
      assert again.revoked_at == revoked.revoked_at
      assert {:ok, _} = IngestTokens.verify(other_raw)
    end
  end

  describe "replace/2" do
    test "creates a token for the device and revokes only that device's other tokens" do
      {:ok, old_raw, _old} = IngestTokens.create("Old card", "pi4-a")
      {:ok, older_raw, older} = IngestTokens.create("Older card", "pi4-a")
      {:ok, older} = IngestTokens.revoke(older)
      {:ok, phone_raw, _phone} = IngestTokens.create("Phone", "iphone")

      assert {:ok, raw, %IngestToken{device: "pi4-a", name: "New card"}} =
               IngestTokens.replace("New card", "pi4-a")

      assert {:ok, _} = IngestTokens.verify(raw)
      assert :error = IngestTokens.verify(old_raw)
      assert :error = IngestTokens.verify(older_raw)
      assert {:ok, _} = IngestTokens.verify(phone_raw)
      # The earlier revocation is kept, not overwritten.
      assert Repo.get!(IngestToken, older.id).revoked_at == older.revoked_at
    end

    test "revokes nothing when the new token is invalid" do
      {:ok, old_raw, _old} = IngestTokens.create("Old card", "pi4-a")

      assert {:error, changeset} = IngestTokens.replace(" ", "pi4-a")
      assert %{name: [_]} = errors_on(changeset)
      assert {:ok, _} = IngestTokens.verify(old_raw)
    end
  end

  describe "revoke/2" do
    test "the owner revokes a token; a reader cannot" do
      {owner, _} = owner_fixture()
      {reader, _} = reader_fixture(owner)
      {:ok, raw, token} = IngestTokens.create("Phone", "iphone")

      assert {:error, :forbidden} = IngestTokens.revoke(Scope.for_user(reader), token)
      assert {:ok, _} = IngestTokens.verify(raw)

      assert {:ok, %IngestToken{revoked_at: %DateTime{}}} =
               IngestTokens.revoke(Scope.for_user(owner), token)

      assert :error = IngestTokens.verify(raw)
    end

    test "a copy loaded before another revoke keeps the first revocation time" do
      {owner, _} = owner_fixture()
      {:ok, _raw, loaded} = IngestTokens.create("Phone", "iphone")
      {:ok, first} = IngestTokens.revoke(loaded)

      assert {:ok, %IngestToken{revoked_at: at}} =
               IngestTokens.revoke(Scope.for_user(owner), loaded)

      assert at == first.revoked_at
    end
  end

  describe "list/1" do
    test "lists every token for the owner, revoked ones included, and none for a reader" do
      {owner, _} = owner_fixture()
      {reader, _} = reader_fixture(owner)
      {:ok, _raw, a} = IngestTokens.create("A", "iphone")
      {:ok, _raw, b} = IngestTokens.create("B", "ipad")
      {:ok, _} = IngestTokens.revoke(a)

      assert [b.id, a.id] == Enum.map(IngestTokens.list(Scope.for_user(owner)), & &1.id)
      assert [] == IngestTokens.list(Scope.for_user(reader))
    end
  end
end
