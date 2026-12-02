defmodule Overlander.Accounts.WebAuthn do
  @moduledoc """
  Passkey ceremonies on top of Wax. Builds the options the browser needs and
  checks what it sends back. Binary fields travel as unpadded base64url.

  Config: `config :overlander, :webauthn, origin: "https://...", rp_id: "..."`.
  """

  alias Overlander.Accounts.Passkey

  @rp_name "Overlander"
  @timeout_s 300

  @type credential :: %{
          credential_id: binary(),
          cose_key: binary(),
          aaguid: binary() | nil,
          sign_count: non_neg_integer()
        }

  @doc "Challenge plus browser options for `navigator.credentials.create`."
  @spec registration_options(binary(), String.t()) :: {Wax.Challenge.t(), map()}
  def registration_options(user_handle, display_name) do
    challenge =
      Wax.new_registration_challenge(
        wax_opts(attestation: "none", user_verification: "preferred")
      )

    options = %{
      "challenge" => b64(challenge.bytes),
      "rp" => %{"id" => challenge.rp_id, "name" => @rp_name},
      "user" => %{"id" => b64(user_handle), "name" => display_name, "displayName" => display_name},
      "pubKeyCredParams" => [
        %{"type" => "public-key", "alg" => -7},
        %{"type" => "public-key", "alg" => -257}
      ],
      "authenticatorSelection" => %{
        "residentKey" => "required",
        "requireResidentKey" => true,
        "userVerification" => "preferred"
      },
      "attestation" => "none",
      "timeout" => @timeout_s * 1000
    }

    {challenge, options}
  end

  @doc "Checks a `create` response. Returns what must be stored for the passkey."
  @spec register(Wax.Challenge.t(), map()) :: {:ok, credential()} | {:error, term()}
  def register(%Wax.Challenge{} = challenge, %{
        "attestationObject" => att_b64,
        "clientDataJSON" => cdj_b64
      }) do
    with {:ok, att} <- unb64(att_b64),
         {:ok, cdj} <- unb64(cdj_b64),
         {:ok, {auth_data, _attestation}} <- Wax.register(att, cdj, challenge) do
      acd = auth_data.attested_credential_data

      {:ok,
       %{
         credential_id: acd.credential_id,
         cose_key: Passkey.encode_cose_key(acd.credential_public_key),
         aaguid: acd.aaguid,
         sign_count: auth_data.sign_count
       }}
    end
  end

  def register(_challenge, _params), do: {:error, :malformed}

  @doc "Challenge plus browser options for `navigator.credentials.get` (no username)."
  @spec authentication_options() :: {Wax.Challenge.t(), map()}
  def authentication_options do
    challenge = Wax.new_authentication_challenge(wax_opts(user_verification: "preferred"))

    options = %{
      "challenge" => b64(challenge.bytes),
      "rpId" => challenge.rp_id,
      "userVerification" => "preferred",
      "timeout" => @timeout_s * 1000
    }

    {challenge, options}
  end

  @doc """
  Checks a `get` response against a stored passkey. Returns the new
  signature counter. A counter that fails to grow (when the authenticator
  keeps one) hints at a cloned key and is refused.
  """
  @spec authenticate(Wax.Challenge.t(), Passkey.t(), map()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def authenticate(%Wax.Challenge{} = challenge, %Passkey{} = passkey, %{
        "authenticatorData" => ad_b64,
        "signature" => sig_b64,
        "clientDataJSON" => cdj_b64
      }) do
    with {:ok, auth_data_bin} <- unb64(ad_b64),
         {:ok, sig} <- unb64(sig_b64),
         {:ok, cdj} <- unb64(cdj_b64),
         {:ok, auth_data} <-
           Wax.authenticate(
             passkey.credential_id,
             auth_data_bin,
             sig,
             cdj,
             challenge,
             [{passkey.credential_id, Passkey.cose_key_map(passkey)}]
           ),
         :ok <- counter_moved(passkey.sign_count, auth_data.sign_count) do
      {:ok, auth_data.sign_count}
    end
  end

  def authenticate(_challenge, _passkey, _params), do: {:error, :malformed}

  @doc "Decodes unpadded base64url."
  @spec unb64(term()) :: {:ok, binary()} | {:error, :bad_base64}
  def unb64(value) when is_binary(value) do
    case Base.url_decode64(value, padding: false) do
      {:ok, bin} -> {:ok, bin}
      :error -> {:error, :bad_base64}
    end
  end

  def unb64(_), do: {:error, :bad_base64}

  @doc "Encodes as unpadded base64url."
  @spec b64(binary()) :: String.t()
  def b64(bin), do: Base.url_encode64(bin, padding: false)

  defp counter_moved(0, 0), do: :ok
  defp counter_moved(stored, new) when new > stored, do: :ok
  defp counter_moved(_stored, _new), do: {:error, :sign_count_did_not_increase}

  defp wax_opts(extra) do
    settings = Application.fetch_env!(:overlander, :webauthn)

    [
      origin: Keyword.fetch!(settings, :origin),
      rp_id: Keyword.get(settings, :rp_id, :auto),
      timeout: @timeout_s
    ] ++ extra
  end
end
