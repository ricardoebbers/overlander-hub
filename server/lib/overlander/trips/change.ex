defmodule Overlander.Trips.Change do
  @moduledoc """
  A line of a trip's history (#10, ADR 0021): who (`user`, nil for the ticker
  that starts a trip or once the person is removed), when, what kind of item
  (`item_type`) and which one (`item_id`), what it was called (`label`) and the
  day it was on (`day`, its number then), what was done (`action`), and:

    * `diff`: for an edit or a move, `field => [before, after]` of the fields
      that changed, as JSON values; for an applied day split, `%{"days" => n}`;
    * `snapshot`: for a removal, or a leg a day split replaced
      (`"replaced"`, #188), the item as it was with what it held (`dump/1`
      of each), which undoing puts back. `undone_at` says it was.

  Written by `Overlander.Trips` in the same transaction as the change.
  """
  use Ecto.Schema

  alias Overlander.Accounts.User

  alias Overlander.Trips.{
    ChecklistItem,
    Contact,
    Day,
    Document,
    Holiday,
    Leg,
    Lodging,
    OvernightPlace,
    Requirement,
    Road,
    SplitLimits,
    StayCandidate,
    Stop,
    Traveller,
    Trip
  }

  @type t :: %__MODULE__{}

  schema "trip_changes" do
    field :item_type, :string
    field :item_id, :integer
    field :label, :string
    field :day, :integer
    field :action, :string
    field :diff, :map
    field :snapshot, :map
    field :undone_at, :utc_datetime

    belongs_to :trip, Trip
    belongs_to :user, User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @types %{
    Trip => "trip",
    Day => "day",
    Leg => "leg",
    Stop => "stop",
    Lodging => "lodging",
    StayCandidate => "stay_candidate",
    Contact => "contact",
    Traveller => "traveller",
    Document => "document",
    Holiday => "holiday",
    Requirement => "requirement",
    Road => "road",
    OvernightPlace => "overnight_place",
    ChecklistItem => "checklist_item",
    SplitLimits => "split_limits"
  }

  @schemas Map.new(@types, fn {schema, type} -> {type, schema} end)

  @doc "The `item_type` of an item."
  def type(%schema{}), do: Map.fetch!(@types, schema)

  @doc "The schema an `item_type` names."
  def schema(type), do: Map.fetch!(@schemas, type)

  @doc "What an item is called, as the history shows it."
  def label(%Day{title: title}), do: title
  def label(%Document{kind: kind, owner_name: nil}), do: kind
  def label(%Document{kind: kind, owner_name: name}), do: "#{kind} · #{name}"
  def label(%Requirement{document_kind: kind}), do: kind
  def label(%ChecklistItem{label: label}), do: label
  def label(%SplitLimits{}), do: nil
  def label(%{name: name}), do: name

  @doc "An item's own fields as JSON values (no associations, no virtual fields)."
  @spec dump(struct()) :: map()
  def dump(item),
    do: item |> Ecto.embedded_dump(:json) |> Map.new(fn {k, v} -> {to_string(k), json(v)} end)

  # Decimals and the like as JSON gives them back, so a stored value compares
  # equal to a fresh one.
  defp json(value), do: value |> Jason.encode!() |> Jason.decode!()

  # shortcut: snapshots are not migrated with the schemas, revisit when a trip field is renamed or required (#187)
  @doc "An item back from `dump/1`, ready to insert again with its own id."
  @spec load(String.t(), map()) :: struct()
  def load(type, data),
    do: type |> schema() |> Ecto.embedded_load(data, :json) |> Ecto.put_meta(state: :built)

  # Bookkeeping, links, and what the routing job derives: not the owner's edit.
  @not_edits ~w(id inserted_at updated_at position trip_id day_id leg_id stay_candidate_id
                route route_key route_metres route_seconds route_failed_key started_at finished_at
                split_limits applies_to removed_at)

  @doc "`field => [before, after]` for the fields that differ between two versions of an item."
  @spec diff(struct(), struct()) :: map()
  def diff(before, changed) do
    old = dump(before)

    for {field, new} <- dump(changed),
        field not in @not_edits,
        old[field] != new,
        into: %{},
        do: {field, [old[field], new]}
  end
end
