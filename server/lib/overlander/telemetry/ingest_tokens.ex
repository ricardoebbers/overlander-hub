defmodule Overlander.Telemetry.IngestTokens do
  @moduledoc """
  Creates, checks and revokes ingest tokens (SG-04: revocable per device).

  A raw token is 32 random bytes in URL-safe Base64 without padding. It is
  returned once by `create/2` and never stored: the database keeps only its
  SHA-256. `verify/1` hashes what it is given and looks the hash up, so the
  comparison never walks the secret byte by byte.
  """

  import Ecto.Query

  alias Overlander.Accounts.Scope
  alias Overlander.Repo
  alias Overlander.Telemetry.IngestToken

  @token_bytes 32
  @stream_bytes 8
  # A real token is 43 characters; anything far longer is not worth hashing.
  @max_raw_length 256

  @doc """
  Creates a token for `device`. Returns the raw token (show it once, it cannot
  be recovered) and the stored row.
  """
  @spec create(String.t(), String.t()) ::
          {:ok, String.t(), IngestToken.t()} | {:error, Ecto.Changeset.t()}
  def create(name, device) do
    raw = @token_bytes |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    attrs = %{
      name: name,
      device: device,
      stream: @stream_bytes |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower),
      token_hash: hash(raw)
    }

    case %IngestToken{} |> IngestToken.create_changeset(attrs) |> Repo.insert() do
      {:ok, token} -> {:ok, raw, token}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  Returns the active token matching `raw` and records that it was used.
  Unknown, malformed and revoked tokens all give `:error`.
  """
  @spec verify(term()) :: {:ok, IngestToken.t()} | :error
  def verify(raw) when is_binary(raw) and byte_size(raw) in 1..@max_raw_length do
    case Repo.get_by(IngestToken, token_hash: hash(raw)) do
      %IngestToken{revoked_at: nil} = token -> {:ok, touch(token)}
      _revoked_or_unknown -> :error
    end
  end

  def verify(_raw), do: :error

  @doc """
  Revokes a token and closes the hub sockets open with it. Revoking it again
  keeps the first revocation time.
  """
  @spec revoke(IngestToken.t()) :: {:ok, IngestToken.t()} | {:error, Ecto.Changeset.t()}
  def revoke(%IngestToken{revoked_at: nil} = token) do
    with {:ok, token} <-
           token |> Ecto.Changeset.change(revoked_at: DateTime.utc_now()) |> Repo.update() do
      # A socket checks its token once, at connect; this ends the open ones.
      Phoenix.PubSub.broadcast(
        Overlander.PubSub,
        socket_id(token.id),
        %Phoenix.Socket.Broadcast{topic: socket_id(token.id), event: "disconnect", payload: %{}}
      )

      {:ok, token}
    end
  end

  def revoke(%IngestToken{} = token), do: {:ok, token}

  @doc """
  Revokes a token as `revoke/1` does, for the owner only. Reads the stored
  row first, so a copy loaded before someone else revoked it keeps the first
  revocation time.
  """
  @spec revoke(Scope.t(), IngestToken.t()) ::
          {:ok, IngestToken.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def revoke(%Scope{} = scope, %IngestToken{id: id}) do
    if Scope.owner?(scope),
      do: IngestToken |> Repo.get!(id) |> revoke(),
      else: {:error, :forbidden}
  end

  @doc """
  Creates a token for `device` as `create/2` does, then revokes every other
  live token of that device. Used when a device is (re)provisioned: the token
  on the card it replaces must stop working. Nothing is revoked if the new
  token cannot be created.
  """
  @spec replace(String.t(), String.t()) ::
          {:ok, String.t(), IngestToken.t()} | {:error, Ecto.Changeset.t()}
  def replace(name, device) do
    with {:ok, raw, token} <- create(name, device) do
      IngestToken
      |> where([t], t.device == ^device and is_nil(t.revoked_at) and t.id != ^token.id)
      |> Repo.all()
      |> Enum.each(&({:ok, _} = revoke(&1)))

      {:ok, raw, token}
    end
  end

  @doc "Every token, newest first, revoked ones included; none unless the scope is the owner's."
  @spec list(Scope.t()) :: [IngestToken.t()]
  def list(%Scope{} = scope) do
    if Scope.owner?(scope),
      do: IngestToken |> order_by(desc: :inserted_at, desc: :id) |> Repo.all(),
      else: []
  end

  @doc "Id of the hub sockets opened with the token `id` (`OverlanderWeb.HubSocket`)."
  @spec socket_id(integer()) :: String.t()
  def socket_id(id), do: "ingest_token:#{id}"

  defp touch(token) do
    token |> Ecto.Changeset.change(last_used_at: DateTime.utc_now()) |> Repo.update!()
  end

  defp hash(raw), do: :crypto.hash(:sha256, raw)
end
