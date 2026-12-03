defmodule Overlander.Trips.Road do
  @moduledoc """
  A road a day uses, in order among the day's roads (#122), as the owner fills
  it in from the sources they trust: its name or number, distance, share of
  dual carriageway, toll, operator, surface, a state, a short note, the links
  it came from and the date it was checked. Nothing fills it on its own.

  A road's information counts for the trip's `road_check_days`; after that,
  or when it has no checked date, the editor asks to check it again
  (`check_again?/3`).
  """
  use Ecto.Schema

  use Gettext, backend: OverlanderWeb.Gettext

  import Ecto.Changeset

  alias Overlander.Trips.{Day, Lodging}

  @type t :: %__MODULE__{}

  # The states contracts/trip.schema.json lists, here from best to worst: the
  # order `worst/1` ranks by, so keep it when the list changes.
  @states ~w(fine no_recent_data attention risk)
  @max_sources 10

  schema "trip_roads" do
    field :position, :integer
    field :name, :string
    field :distance_km, :float
    field :dual_carriageway_pct, :integer
    field :toll, :string
    field :operator, :string
    field :surface, :string
    field :state, :string
    field :notes, :string
    field :sources, {:array, :string}, default: []
    field :checked_on, :date

    belongs_to :day, Day

    timestamps(type: :utc_datetime)
  end

  def states, do: @states

  @doc """
  Fields as the owner edits them. `sources` comes as a list (an import) or as
  the form's text, one link per line.
  """
  def changeset(road, attrs) do
    road
    |> cast(split_sources(attrs), [
      :name,
      :distance_km,
      :dual_carriageway_pct,
      :toll,
      :operator,
      :surface,
      :state,
      :notes,
      :sources,
      :checked_on
    ])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :state])
    |> validate_length(:name, max: 120)
    |> validate_length(:toll, max: 120)
    |> validate_length(:operator, max: 120)
    |> validate_length(:surface, max: 120)
    |> validate_length(:notes, max: 500)
    |> validate_inclusion(:state, @states)
    |> validate_number(:distance_km, greater_than: 0, less_than_or_equal_to: 10_000)
    |> validate_number(:dual_carriageway_pct,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100
    )
    |> validate_length(:sources, max: @max_sources)
    |> validate_change(:sources, &source_links/2)
    |> validate_change(:checked_on, &not_ahead/2)
  end

  defp split_sources(%{"sources" => text} = attrs) when is_binary(text),
    do: %{attrs | "sources" => String.split(text, ~r/\s+/, trim: true)}

  defp split_sources(%{sources: text} = attrs) when is_binary(text),
    do: %{attrs | sources: String.split(text, ~r/\s+/, trim: true)}

  defp split_sources(attrs), do: attrs

  # Rendered as links: web addresses only, as a lodging's booking link.
  defp source_links(field, urls) do
    too_long =
      if Enum.any?(urls, &(String.length(&1) > 2000)),
        do: [{field, {"should be at most %{count} character(s)", count: 2000}}],
        else: []

    Enum.take(too_long ++ Enum.flat_map(urls, &Lodging.web_link(field, &1)), 1)
  end

  # A date ahead (a typo in the year) would never ask to check the road again.
  # A day of slack, for the owner's time zone being ahead of UTC.
  defp not_ahead(field, date) do
    if Date.diff(date, Date.utc_today()) > 1,
      do: [{field, dgettext_noop("errors", "must not be in the future")}],
      else: []
  end

  @doc """
  The worst state among `roads` (risk, then attention, then no recent data,
  then fine), or nil without roads.
  """
  @spec worst([t()]) :: String.t() | nil
  def worst([]), do: nil

  def worst(roads) do
    roads
    |> Enum.map(& &1.state)
    |> Enum.max_by(fn state -> Enum.find_index(@states, &(&1 == state)) end)
  end

  @doc """
  Whether a road's information is older than `limit_days` on `today`, or it
  has no checked date.
  """
  @spec check_again?(t(), pos_integer(), Date.t()) :: boolean()
  def check_again?(%__MODULE__{checked_on: nil}, _limit_days, _today), do: true

  def check_again?(%__MODULE__{checked_on: checked_on}, limit_days, today),
    do: Date.diff(today, checked_on) > limit_days
end
