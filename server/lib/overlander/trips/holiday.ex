defmodule Overlander.Trips.Holiday do
  @moduledoc """
  An entry of the trip's holiday calendar (#121): a public holiday or a
  school-holiday period of a country the owner names as free text, from
  `starts_on` to `ends_on` (blank: that one day). The owner keeps it; nothing
  fills it on its own. A border day's expected wait is estimated from it
  (`Overlander.Trips.BorderWait`), for the countries the day names.
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.Trip

  @type t :: %__MODULE__{}

  @kinds ~w(public school)
  # A school year's longest break, with room to spare; also bounds the days
  # the estimate walks through.
  @max_days 366

  schema "trip_holidays" do
    field :country, :string
    field :kind, :string
    field :name, :string
    field :starts_on, :date
    field :ends_on, :date

    belongs_to :trip, Trip

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds

  @doc false
  def changeset(holiday, attrs) do
    holiday
    |> cast(attrs, [:country, :kind, :name, :starts_on, :ends_on])
    |> update_change(:country, &(&1 && String.trim(&1)))
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:country, :kind, :name, :starts_on])
    |> validate_inclusion(:kind, @kinds)
    |> validate_length(:country, max: 120)
    |> validate_length(:name, max: 120)
    |> validate_period()
  end

  defp validate_period(changeset) do
    from = get_field(changeset, :starts_on)
    to = get_field(changeset, :ends_on)

    cond do
      is_nil(from) or is_nil(to) ->
        changeset

      Date.before?(to, from) ->
        add_error(changeset, :ends_on, dgettext_noop("errors", "must not be before the start"))

      Date.diff(to, from) >= @max_days ->
        add_error(
          changeset,
          :ends_on,
          dgettext_noop("errors", "must be within a year of the start")
        )

      true ->
        changeset
    end
  end

  @doc "The last day of the entry: `ends_on`, or `starts_on` for a single day."
  @spec last_day(t()) :: Date.t()
  def last_day(%__MODULE__{starts_on: from, ends_on: nil}), do: from
  def last_day(%__MODULE__{ends_on: to}), do: to
end
