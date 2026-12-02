defmodule Overlander.Telemetry.Reading do
  @moduledoc "One stored telemetry envelope."
  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "readings" do
    field :device, :string
    field :stream, :string
    field :seq, :integer
    field :source, :string
    field :type, :string
    field :ts, :utc_datetime_usec
    field :data, :map
    field :contract_version, :integer

    timestamps(type: :utc_datetime_usec, inserted_at: :received_at, updated_at: false)
  end

  @required ~w(device stream seq source type ts data contract_version)a

  @doc false
  def changeset(reading, attrs) do
    reading
    |> cast(attrs, @required)
    |> validate_required(@required)
    |> validate_number(:seq, greater_than_or_equal_to: 0)
  end
end
