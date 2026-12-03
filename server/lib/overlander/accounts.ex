defmodule Overlander.Accounts do
  @moduledoc """
  People, their passkeys, browser sessions and invites (US-01..US-03, SG-01).

  Functions that change other people's accounts take a `Scope` and only work
  for the owner. Tokens (invite links, sessions) are random; only their
  SHA-256 is stored.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Overlander.Accounts.{Invite, Passkey, Scope, Session, User, WebAuthn}
  alias Overlander.Repo

  @invite_ttl_hours 72
  @session_ttl_days 60

  # ── Invites ────────────────────────────────────────────────────────────

  @doc "Access profile each invite template starts with (NT-05). The owner can change it later."
  @spec template_profile(String.t()) :: map()
  def template_profile("owner"),
    do: %{
      can_live_video: true,
      can_album: true,
      can_chat: true
    }

  def template_profile("esposa"), do: template_profile("owner")

  def template_profile("amigo"),
    do: %{
      can_live_video: false,
      can_album: true,
      can_chat: true
    }

  def template_profile("custom"),
    do: %{
      can_live_video: false,
      can_album: false,
      can_chat: false
    }

  @doc "Whether the trip already has an owner."
  @spec owner_exists?() :: boolean()
  def owner_exists?, do: Repo.exists?(from u in User, where: u.role == "owner")

  @doc """
  First-run invite for the owner. Refused once an owner exists; after that,
  only the owner can invite (a lost-phone link for the owner included).
  """
  @spec create_owner_invite() :: {:ok, String.t(), Invite.t()} | {:error, :owner_exists}
  def create_owner_invite do
    if owner_exists?(),
      do: {:error, :owner_exists},
      else: insert_invite(%{role: "owner", template: "owner"})
  end

  @doc "Owner invites a new reader with a template (`esposa`, `amigo` or `custom`)."
  @spec create_reader_invite(Scope.t(), map()) ::
          {:ok, String.t(), Invite.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def create_reader_invite(%Scope{} = scope, attrs) do
    with :ok <- require_owner(scope) do
      insert_invite(%{
        role: "reader",
        template: attrs[:template] || attrs["template"] || "custom",
        name_hint: attrs[:name_hint] || attrs["name_hint"],
        created_by_id: scope.user.id
      })
    end
  end

  @doc "Owner creates a link that adds a passkey to an existing person (lost or new device)."
  @spec create_device_invite(Scope.t(), User.t()) ::
          {:ok, String.t(), Invite.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def create_device_invite(%Scope{} = scope, %User{} = user) do
    with :ok <- require_owner(scope) do
      insert_invite(%{
        role: user.role,
        template: "custom",
        name_hint: user.name,
        user_id: user.id,
        created_by_id: scope.user.id
      })
    end
  end

  defp insert_invite(attrs) do
    raw = random_token()
    expires_at = DateTime.utc_now(:second) |> DateTime.add(@invite_ttl_hours, :hour)

    %Invite{}
    |> Invite.changeset(Map.merge(attrs, %{token_hash: hash(raw), expires_at: expires_at}))
    |> Repo.insert()
    |> case do
      {:ok, invite} -> {:ok, raw, invite}
      error -> error
    end
  end

  @doc "Invites still open, newest first (owner only)."
  @spec list_open_invites(Scope.t()) :: [Invite.t()]
  def list_open_invites(%Scope{} = scope) do
    if Scope.owner?(scope) do
      now = DateTime.utc_now()

      from(i in Invite,
        where: is_nil(i.used_at) and is_nil(i.revoked_at) and i.expires_at > ^now,
        order_by: [desc: i.inserted_at, desc: i.id],
        preload: :user
      )
      |> Repo.all()
    else
      []
    end
  end

  @doc "Owner cancels an invite."
  @spec revoke_invite(Scope.t(), Invite.t()) :: {:ok, Invite.t()} | {:error, :forbidden}
  def revoke_invite(%Scope{} = scope, %Invite{} = invite) do
    with :ok <- require_owner(scope) do
      invite |> Ecto.Changeset.change(revoked_at: DateTime.utc_now(:second)) |> Repo.update()
    end
  end

  @doc "Looks up an invite link. Tells apart unknown, used/revoked and expired links."
  @spec fetch_invite(String.t()) ::
          {:ok, Invite.t()} | {:error, :not_found | :used | :expired}
  def fetch_invite(raw) when is_binary(raw) do
    case Repo.get_by(Invite, token_hash: hash(raw)) |> Repo.preload(:user) do
      nil -> {:error, :not_found}
      invite -> classify_invite(invite)
    end
  end

  defp classify_invite(invite) do
    cond do
      Invite.usable?(invite, DateTime.utc_now()) -> {:ok, invite}
      invite.used_at || invite.revoked_at -> {:error, :used}
      true -> {:error, :expired}
    end
  end

  @doc """
  Uses an invite: creates the person (or picks the existing one for a device
  invite), stores the passkey and burns the link, all or nothing. The invite
  row is locked so a link cannot be used twice concurrently. A second owner is
  refused with `:owner_exists` when the transaction commits (two owner invites
  redeemed one after the other or at the same time).
  """
  @spec accept_invite(String.t(), map(), WebAuthn.credential(), String.t()) ::
          {:ok, User.t()} | {:error, term()}
  def accept_invite(raw, person, credential, label) do
    Multi.new()
    |> Multi.run(:invite, fn repo, _ -> lock_usable_invite(repo, raw) end)
    |> Multi.run(:user, fn repo, %{invite: invite} -> user_for_invite(repo, invite, person) end)
    |> Multi.run(:passkey, fn repo, %{user: user} ->
      %Passkey{user_id: user.id}
      |> Passkey.changeset(Map.put(credential, :label, label))
      |> repo.insert()
    end)
    |> Multi.run(:burn, fn repo, %{invite: invite} ->
      invite |> Ecto.Changeset.change(used_at: DateTime.utc_now(:second)) |> repo.update()
    end)
    |> Repo.transact()
    |> case do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, _step, reason, _} -> {:error, reason}
    end
  rescue
    # users_single_owner is checked at commit (#228), after Ecto could map it to
    # the changeset; Postgrex logs the failed commit and reopens the connection.
    # shortcut: two owners inserted in the same microsecond can deadlock at commit and
    # re-raise here, revisit if owner invites are ever redeemed at once (#238)
    error in Postgrex.Error ->
      if match?(%{postgres: %{constraint: "users_single_owner"}}, error),
        do: {:error, :owner_exists},
        else: reraise(error, __STACKTRACE__)
  end

  defp lock_usable_invite(repo, raw) do
    from(i in Invite, where: i.token_hash == ^hash(raw), lock: "FOR UPDATE")
    |> repo.one()
    |> case do
      nil -> {:error, :not_found}
      invite -> classify_invite(invite)
    end
  end

  defp user_for_invite(repo, %Invite{user_id: nil} = invite, person) do
    attrs =
      invite.template
      |> template_profile()
      |> Map.merge(%{name: person.name, webauthn_handle: person.handle, role: invite.role})

    %User{} |> User.create_changeset(attrs) |> repo.insert()
  end

  defp user_for_invite(repo, %Invite{user_id: user_id}, _person) do
    case repo.get(User, user_id) do
      %User{status: "active"} = user -> {:ok, user}
      _ -> {:error, :user_not_active}
    end
  end

  @doc """
  WebAuthn user handle and display name to register a passkey for this
  invite: the existing person's for a device invite, a fresh handle otherwise.
  """
  @spec invite_identity(Invite.t(), String.t()) :: %{handle: binary(), name: String.t()}
  def invite_identity(%Invite{user: %User{} = user}, _typed_name),
    do: %{handle: user.webauthn_handle, name: user.name}

  def invite_identity(%Invite{}, typed_name),
    do: %{handle: User.new_webauthn_handle(), name: typed_name}

  @doc """
  Finishes an invite: checks the browser's `create` response against the
  challenge, then stores person and passkey. Returns a new session token.
  """
  @spec register_with_invite(String.t(), map(), Wax.Challenge.t(), map(), String.t()) ::
          {:ok, User.t(), String.t()} | {:error, term()}
  def register_with_invite(raw, identity, challenge, response, label) do
    with {:ok, credential} <- WebAuthn.register(challenge, response),
         {:ok, user} <- accept_invite(raw, identity, credential, label) do
      {:ok, user, create_session(user)}
    end
  end

  @doc """
  Checks a passkey sign-in (`get` response) and returns a new session token.
  Unknown passkey, suspended person, a user handle that does not match, or a
  bad signature all come back as errors.
  """
  @spec sign_in_with_passkey(Wax.Challenge.t(), map()) ::
          {:ok, User.t(), String.t()} | {:error, term()}
  def sign_in_with_passkey(challenge, %{"rawId" => raw_id} = response) do
    with {:ok, credential_id} <- WebAuthn.unb64(raw_id),
         {:ok, passkey} <- known_passkey(credential_id),
         :ok <- active(passkey.user),
         :ok <- handle_matches(passkey.user, response["userHandle"]),
         {:ok, sign_count} <- WebAuthn.authenticate(challenge, passkey, response),
         {:ok, _} <- record_passkey_use(passkey, sign_count) do
      {:ok, passkey.user, create_session(passkey.user)}
    end
  end

  def sign_in_with_passkey(_challenge, _response), do: {:error, :malformed}

  defp known_passkey(credential_id) do
    case get_passkey_by_credential_id(credential_id) do
      nil -> {:error, :unknown_passkey}
      passkey -> {:ok, passkey}
    end
  end

  defp active(%User{status: "active"}), do: :ok
  defp active(_), do: {:error, :user_not_active}

  defp handle_matches(_user, nil), do: :ok

  defp handle_matches(user, encoded) do
    case WebAuthn.unb64(encoded) do
      {:ok, handle} when handle == user.webauthn_handle -> :ok
      _ -> {:error, :user_handle_mismatch}
    end
  end

  # ── Passkeys ───────────────────────────────────────────────────────────

  @doc "Passkey with its user, by WebAuthn credential id."
  @spec get_passkey_by_credential_id(binary()) :: Passkey.t() | nil
  def get_passkey_by_credential_id(credential_id) do
    Passkey |> Repo.get_by(credential_id: credential_id) |> Repo.preload(:user)
  end

  @doc "Records a successful sign-in with a passkey."
  @spec record_passkey_use(Passkey.t(), non_neg_integer()) :: {:ok, Passkey.t()}
  def record_passkey_use(%Passkey{} = passkey, sign_count) do
    passkey
    |> Ecto.Changeset.change(sign_count: sign_count, last_used_at: DateTime.utc_now(:second))
    |> Repo.update()
  end

  @doc "Signed-in person adds a passkey for another device of theirs."
  @spec add_passkey(Scope.t(), Wax.Challenge.t(), map(), String.t()) ::
          {:ok, Passkey.t()} | {:error, term()}
  def add_passkey(%Scope{user: %User{} = user}, challenge, response, label) do
    with {:ok, credential} <- WebAuthn.register(challenge, response) do
      %Passkey{user_id: user.id}
      |> Passkey.changeset(Map.put(credential, :label, label))
      |> Repo.insert()
    end
  end

  @doc "Passkeys of a user, oldest first."
  @spec list_passkeys(User.t()) :: [Passkey.t()]
  def list_passkeys(%User{id: id}) do
    Repo.all(
      from p in Passkey, where: p.user_id == ^id, order_by: [asc: p.inserted_at, asc: p.id]
    )
  end

  @doc "A passkey by id, if the scope may manage it (own, or anyone's for the owner)."
  @spec get_passkey(Scope.t(), integer() | String.t()) :: Passkey.t() | nil
  def get_passkey(%Scope{} = scope, id) do
    case Repo.get(Passkey, id) do
      %Passkey{} = passkey when passkey.user_id == scope.user.id -> passkey
      %Passkey{} = passkey -> if Scope.owner?(scope), do: passkey
      nil -> nil
    end
  end

  @doc "Removes a passkey (own, or anyone's for the owner). The last one cannot go."
  @spec delete_passkey(Scope.t(), Passkey.t()) ::
          {:ok, Passkey.t()} | {:error, :forbidden | :last_passkey}
  def delete_passkey(%Scope{} = scope, %Passkey{} = passkey) do
    cond do
      not (Scope.owner?(scope) or scope.user.id == passkey.user_id) ->
        {:error, :forbidden}

      Repo.aggregate(where(Passkey, user_id: ^passkey.user_id), :count) <= 1 ->
        {:error, :last_passkey}

      true ->
        Repo.delete(passkey)
    end
  end

  # ── Sessions ───────────────────────────────────────────────────────────

  @doc "Starts a browser session. Returns the raw token for the cookie."
  @spec create_session(User.t()) :: String.t()
  def create_session(%User{id: user_id}) do
    raw = random_token()
    Repo.insert!(%Session{user_id: user_id, token_hash: hash(raw)})
    raw
  end

  @doc "Active user behind a session token, or nil (expired, suspended, unknown)."
  @spec get_user_by_session(String.t()) :: User.t() | nil
  def get_user_by_session(raw) when is_binary(raw) do
    oldest = DateTime.utc_now() |> DateTime.add(-@session_ttl_days, :day)

    from(u in User,
      join: s in Session,
      on: s.user_id == u.id,
      where: s.token_hash == ^hash(raw) and s.inserted_at > ^oldest and u.status == "active"
    )
    |> Repo.one()
  end

  def get_user_by_session(_), do: nil

  @doc "Ends one session."
  @spec delete_session(String.t()) :: :ok
  def delete_session(raw) when is_binary(raw) do
    Repo.delete_all(from s in Session, where: s.token_hash == ^hash(raw))
    :ok
  end

  @doc "Topic that live sockets of a user subscribe to, to be cut off on suspension."
  @spec live_socket_id(User.t() | integer()) :: String.t()
  def live_socket_id(%User{id: id}), do: live_socket_id(id)
  def live_socket_id(id) when is_integer(id), do: "users_live:#{id}"

  defp end_all_sessions(%User{} = user) do
    Repo.delete_all(from s in Session, where: s.user_id == ^user.id)
    OverlanderWeb.Endpoint.broadcast(live_socket_id(user), "disconnect", %{})
    :ok
  end

  # ── People (owner) ─────────────────────────────────────────────────────

  @doc "Everyone, owner first, then by name."
  @spec list_users(Scope.t()) :: [User.t()]
  def list_users(%Scope{} = scope) do
    if Scope.owner?(scope) do
      Repo.all(from u in User, order_by: [desc: u.role == "owner", asc: u.name])
    else
      []
    end
  end

  @doc "A user by id, for the owner."
  @spec get_user!(Scope.t(), integer() | String.t()) :: User.t()
  def get_user!(%Scope{} = scope, id) do
    :ok = require_owner(scope)
    Repo.get!(User, id)
  end

  @doc "Owner changes someone's access profile. Open screens reload with the new profile."
  @spec update_profile(Scope.t(), User.t(), map()) ::
          {:ok, User.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def update_profile(%Scope{} = scope, %User{} = user, attrs) do
    with :ok <- require_owner(scope),
         {:ok, user} <- user |> User.profile_changeset(attrs) |> Repo.update() do
      OverlanderWeb.Endpoint.broadcast(live_socket_id(user), "disconnect", %{})
      {:ok, user}
    end
  end

  @doc "Name change: the person themself or the owner."
  @spec update_name(Scope.t(), User.t(), map()) ::
          {:ok, User.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def update_name(%Scope{} = scope, %User{} = user, attrs) do
    if Scope.owner?(scope) or scope.user.id == user.id,
      do: user |> User.name_changeset(attrs) |> Repo.update(),
      else: {:error, :forbidden}
  end

  @doc "A person's own UI language (nil or \"\" goes back to the browser's)."
  @spec update_locale(Scope.t(), User.t(), map()) :: {:ok, User.t()} | {:error, term()}
  def update_locale(%Scope{user: %User{id: id}}, %User{id: id} = user, attrs),
    do: user |> User.locale_changeset(attrs) |> Repo.update()

  def update_locale(_scope, _user, _attrs), do: {:error, :forbidden}

  @doc "Suspends a reader now: sessions end and open screens disconnect (US-03)."
  @spec suspend_user(Scope.t(), User.t()) :: {:ok, User.t()} | {:error, term()}
  def suspend_user(%Scope{} = scope, %User{} = user) do
    with :ok <- require_owner(scope),
         :ok <- not_owner(user),
         {:ok, user} <- user |> User.status_changeset("suspended") |> Repo.update() do
      end_all_sessions(user)
      {:ok, user}
    end
  end

  @doc "Lifts a suspension. The person signs in again with their passkey."
  @spec reactivate_user(Scope.t(), User.t()) :: {:ok, User.t()} | {:error, term()}
  def reactivate_user(%Scope{} = scope, %User{} = user) do
    with :ok <- require_owner(scope) do
      user |> User.status_changeset("active") |> Repo.update()
    end
  end

  @doc "Removes a reader with their passkeys and sessions (US-03)."
  @spec delete_user(Scope.t(), User.t()) :: {:ok, User.t()} | {:error, term()}
  def delete_user(%Scope{} = scope, %User{} = user) do
    with :ok <- require_owner(scope),
         :ok <- not_owner(user) do
      end_all_sessions(user)
      Repo.delete(user)
    end
  end

  # ── Helpers ────────────────────────────────────────────────────────────

  defp require_owner(scope), do: if(Scope.owner?(scope), do: :ok, else: {:error, :forbidden})

  defp not_owner(%User{role: "owner"}), do: {:error, :cannot_change_owner}
  defp not_owner(_), do: :ok

  defp random_token, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  defp hash(raw), do: :crypto.hash(:sha256, raw)
end
