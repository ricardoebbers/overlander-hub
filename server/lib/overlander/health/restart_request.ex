defmodule Overlander.Health.RestartRequest do
  @moduledoc """
  The owner asked the car hub to restart one of its processes from a health
  tile (#82, ADR 0023): who, when, which tile (`source`), the hub process it
  names (`target`), and the hub's reply once it came (`result`).
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "hub_restart_requests" do
    field :device, :string
    field :source, :string
    field :target, :string
    field :result, :string
    field :replied_at, :utc_datetime_usec

    belongs_to :user, Overlander.Accounts.User

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
