defmodule Overlander.Accounts.Scope do
  @moduledoc """
  Who is asking. Passed to contexts and templates as `current_scope`.
  """
  alias Overlander.Accounts.User

  defstruct user: nil

  @type t :: %__MODULE__{user: User.t() | nil}

  @doc "Scope for a signed-in user, or nil."
  def for_user(%User{} = user), do: %__MODULE__{user: user}
  def for_user(nil), do: nil

  @doc "Whether the scope belongs to the owner."
  def owner?(%__MODULE__{user: %User{role: "owner"}}), do: true
  def owner?(_), do: false
end
