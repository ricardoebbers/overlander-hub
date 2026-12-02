defmodule Overlander.FakeAuthenticator do
  @moduledoc """
  A software passkey for tests. Produces real WebAuthn responses (attestation
  "none", ES256) for the options the server hands out, so the whole Wax
  verification path runs.
  """

  import Bitwise

  defstruct [:private_key, :x, :y, :credential_id, :user_handle, sign_count: 0]

  @flag_up 0x01
  @flag_uv 0x04
  @flag_at 0x40

  @doc "A fresh authenticator holding one P-256 key."
  def new(opts \\ []) do
    {pub, priv} = :crypto.generate_key(:ecdh, :secp256r1)
    <<4, x::binary-size(32), y::binary-size(32)>> = pub

    %__MODULE__{
      private_key: priv,
      x: x,
      y: y,
      credential_id:
        Keyword.get_lazy(opts, :credential_id, fn -> :crypto.strong_rand_bytes(16) end),
      sign_count: Keyword.get(opts, :sign_count, 0)
    }
  end

  @doc "Answer to `navigator.credentials.create` for the given server options."
  def create(%__MODULE__{} = auth, options, opts \\ []) do
    rp_id = get_in(options, ["rp", "id"])
    cdj = client_data("webauthn.create", options["challenge"], opts)

    auth_data =
      rp_hash(rp_id) <>
        <<@flag_up ||| @flag_uv ||| @flag_at, auth.sign_count::32>> <>
        <<0::128, byte_size(auth.credential_id)::16>> <> auth.credential_id <> cose_key(auth)

    att =
      CBOR.encode(%{
        "fmt" => "none",
        "attStmt" => %{},
        "authData" => %CBOR.Tag{tag: :bytes, value: auth_data}
      })

    user_handle = options |> get_in(["user", "id"]) |> Base.url_decode64!(padding: false)

    response = %{
      "rawId" => b64(auth.credential_id),
      "attestationObject" => b64(att),
      "clientDataJSON" => b64(cdj)
    }

    {%{auth | user_handle: user_handle}, response}
  end

  @doc """
  Answer to `navigator.credentials.get`. Bumps the counter unless the
  authenticator keeps it at zero (synced passkeys do). `:sign_count` forces a value.
  """
  def get(%__MODULE__{} = auth, options, opts \\ []) do
    count =
      Keyword.get_lazy(opts, :sign_count, fn ->
        if auth.sign_count == 0, do: 0, else: auth.sign_count + 1
      end)

    cdj = client_data("webauthn.get", options["challenge"], opts)
    auth_data = rp_hash(options["rpId"]) <> <<@flag_up ||| @flag_uv, count::32>>

    signature =
      :crypto.sign(:ecdsa, :sha256, auth_data <> :crypto.hash(:sha256, cdj), [
        auth.private_key,
        :secp256r1
      ])

    response = %{
      "rawId" => b64(Keyword.get(opts, :credential_id, auth.credential_id)),
      "authenticatorData" => b64(auth_data),
      "signature" => b64(signature),
      "clientDataJSON" => b64(cdj),
      "userHandle" =>
        Keyword.get_lazy(opts, :user_handle, fn -> auth.user_handle && b64(auth.user_handle) end)
    }

    {%{auth | sign_count: count}, response}
  end

  defp client_data(type, challenge, opts) do
    JSON.encode!(%{
      "type" => type,
      "challenge" => Keyword.get(opts, :challenge, challenge),
      "origin" => Keyword.get(opts, :origin, origin()),
      "crossOrigin" => false
    })
  end

  defp cose_key(auth) do
    CBOR.encode(%{
      1 => 2,
      3 => -7,
      -1 => 1,
      -2 => %CBOR.Tag{tag: :bytes, value: auth.x},
      -3 => %CBOR.Tag{tag: :bytes, value: auth.y}
    })
  end

  defp origin, do: Application.fetch_env!(:overlander, :webauthn)[:origin]
  defp rp_hash(rp_id), do: :crypto.hash(:sha256, rp_id)
  defp b64(bin), do: Base.url_encode64(bin, padding: false)
end
