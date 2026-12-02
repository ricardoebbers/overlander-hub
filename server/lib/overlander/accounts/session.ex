defmodule Overlander.Accounts.Session do
  @moduledoc "A signed-in browser. Only the SHA-256 of the session token is stored."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "user_sessions" do
    field :token_hash, :binary
    belongs_to :user, Overlander.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
