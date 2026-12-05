defmodule Overlander.Minutes do
  @moduledoc """
  A duration in whole minutes, stored as an integer like `:integer` (#232).
  Casting also takes hours and minutes as the owner types them: "8:30",
  "8h30", "8 h 30", "8h" (510, 510, 510, 480). Anything else is cast as an
  integer, so plain minutes ("480") keep working and the field's own
  validation still judges the number.
  """
  use Ecto.Type

  @hours_minutes ~r/^\s*(\d{1,2})\s*(:|h)\s*([0-5]\d)?\s*$/i

  @impl true
  def type, do: :integer

  @impl true
  def cast(value) when is_binary(value) do
    # "8h" is whole hours; "8:" is refused, since "0:" would quietly be 0 (never, for the alert wait).
    case Regex.run(@hours_minutes, value) do
      [_, hours, separator] when separator in ["h", "H"] -> {:ok, String.to_integer(hours) * 60}
      [_, hours, _, minutes] -> {:ok, String.to_integer(hours) * 60 + String.to_integer(minutes)}
      _ -> Ecto.Type.cast(:integer, String.trim(value))
    end
  end

  def cast(value), do: Ecto.Type.cast(:integer, value)

  @impl true
  def load(value), do: Ecto.Type.load(:integer, value)

  @impl true
  def dump(value), do: Ecto.Type.dump(:integer, value)

  @doc ~s|How a form shows minutes: "8:30", "0:45". Anything else (what was typed) as it is.|
  @spec format(term()) :: term()
  def format(minutes) when is_integer(minutes) and minutes >= 0,
    do:
      "#{div(minutes, 60)}:#{minutes |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}"

  def format(other), do: other
end
