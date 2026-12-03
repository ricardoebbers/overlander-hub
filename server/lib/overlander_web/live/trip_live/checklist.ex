defmodule OverlanderWeb.TripLive.Checklist do
  @moduledoc """
  The trip page's "before departure" list (#116, ADR 0015): "n of m done",
  overdue items and those due within a week first (`Trips.checklist/2`), each
  with its deadline in words and dates; done items can be hidden, and removed
  ones restored. The events (`checklist_*`) are handled by `TripLive.Show`.
  """
  use OverlanderWeb, :html

  alias Overlander.Trips.{ChecklistItem, Trip}
  alias OverlanderWeb.TripLive.Labels

  attr :trip, Trip, required: true
  attr :checklist, :map, required: true, doc: "from `Overlander.Trips.checklist/2`"
  attr :form, :any, required: true, doc: "the item form, or nil"
  attr :editing, :any, required: true, doc: "the item the form is for (no id: a new one), or nil"
  attr :hide_done, :boolean, required: true

  def section(assigns) do
    ~H"""
    <section id="before-departure" class="space-y-2 print:hidden">
      <div class="flex flex-wrap items-center gap-2">
        <h2 class="flex-1 text-lg font-semibold">{gettext("Before departure")}</h2>
        <span :if={@checklist.total > 0} id="checklist-progress" class="text-sm font-medium">
          {gettext("%{done} of %{total} done", done: @checklist.done, total: @checklist.total)}
        </span>
        <button
          :if={@checklist.done > 0}
          id="checklist-hide-done"
          phx-click="checklist_hide_done"
          aria-pressed={to_string(@hide_done)}
          class="btn btn-ghost btn-sm"
        >
          {gettext("Hide done")}
        </button>
      </div>
      <p :if={@checklist.total == 0} class="max-w-prose text-sm text-base-content/70">
        {gettext(
          "Nothing to do yet: documents, insurance, the car, the pet, bookings. A deadline can follow the departure or a trip day."
        )}
      </p>
      <ul id="checklist" class="divide-y">
        <li
          :for={{item, due, status} <- @checklist.items}
          :if={!(@hide_done and item.done) or (@editing && @editing.id == item.id)}
          id={"checklist-item-#{item.id}"}
          data-status={status}
          class="py-2 text-sm space-y-1"
        >
          <div class="flex flex-wrap items-center gap-2">
            <label class="flex min-h-11 min-w-11 flex-1 cursor-pointer items-center gap-2">
              <input
                type="checkbox"
                id={"checklist-done-#{item.id}"}
                checked={item.done}
                phx-click="checklist_tick"
                phx-value-id={item.id}
                phx-value-done={to_string(!item.done)}
                class="checkbox checkbox-sm"
              />
              <span class={["font-medium", item.done && "text-base-content/70 line-through"]}>
                {item.label}
              </span>
            </label>
            <span class="badge badge-sm">{item.category}</span>
            <%!-- On a phone the actions take the last line, under the deadline,
              and Remove its far end, as elsewhere on the trip page. --%>
            <div class="flex items-center gap-1 max-sm:order-last max-sm:w-full">
              <button
                phx-click="checklist_edit"
                phx-value-id={item.id}
                aria-label={gettext("Edit %{item}", item: item.label)}
                class="btn btn-ghost btn-sm"
              >
                {gettext("Edit")}
              </button>
              <button
                phx-click="checklist_remove"
                phx-value-id={item.id}
                data-confirm={gettext("Remove %{item}? It can be restored.", item: item.label)}
                aria-label={gettext("Remove %{item}", item: item.label)}
                class="btn btn-ghost btn-sm text-error ms-auto sm:ms-6"
              >
                <.icon name="hero-trash" class="size-4" />
                {gettext("Remove")}
              </button>
            </div>
            <p
              :if={item.deadline}
              id={"checklist-due-#{item.id}"}
              class="flex basis-full flex-wrap items-center gap-x-2 gap-y-1"
            >
              <.status :if={status == :overdue} level={:red}>{gettext("Overdue")}</.status>
              <.status :if={status == :soon} level={:yellow}>{due_in(due, @checklist.today)}</.status>
              <.status :if={due == :day_removed && !item.done} level={:yellow}>
                {gettext("Its day was removed: edit it to pick another")}
              </.status>
              <span>{deadline(@trip, item, due)}</span>
            </p>
          </div>
          <.item_form
            :if={@editing && @editing.id == item.id}
            form={@form}
            trip={@trip}
          />
        </li>
      </ul>
      <.item_form :if={@editing && @editing.id == nil} form={@form} trip={@trip} />
      <button
        :if={!(@editing && @editing.id == nil)}
        id="checklist-add"
        phx-click="checklist_add"
        class="btn btn-sm"
      >
        + {gettext("To do")}
      </button>
      <%!-- Open or shut is the browser's: a patch keeps it as the owner left it. --%>
      <details
        :if={@checklist.removed != []}
        id="checklist-removed"
        phx-mounted={JS.ignore_attributes("open")}
        class="text-sm"
      >
        <summary class="min-h-11 cursor-pointer py-3">
          {gettext("Removed (%{count})", count: length(@checklist.removed))}
        </summary>
        <ul class="divide-y">
          <li
            :for={item <- @checklist.removed}
            id={"checklist-removed-#{item.id}"}
            class="flex flex-wrap items-center gap-2 py-2"
          >
            <span class="flex-1">{item.label}</span>
            <span class="badge badge-sm">{item.category}</span>
            <button
              phx-click="checklist_restore"
              phx-value-id={item.id}
              aria-label={gettext("Restore %{item}", item: item.label)}
              class="btn btn-sm"
            >
              <.icon name="hero-arrow-uturn-left" class="size-4" />
              {gettext("Restore")}
            </button>
          </li>
        </ul>
      </details>
      <datalist id="checklist-categories">
        <option :for={category <- categories(@checklist)} value={category} />
      </datalist>
    </section>
    """
  end

  attr :form, :any, required: true
  attr :trip, Trip, required: true

  defp item_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id="checklist-form"
      phx-change="checklist_change"
      phx-submit="checklist_save"
      class="max-w-2xl space-y-2"
    >
      <.input field={@form[:label]} label={gettext("To do")} required />
      <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <.input
          field={@form[:category]}
          label={gettext("Category")}
          list="checklist-categories"
          required
        />
        <.input
          field={@form[:deadline]}
          type="select"
          label={gettext("Deadline")}
          options={deadline_options()}
        />
      </div>
      <div :if={@form[:deadline].value == "date"} class="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <.input field={@form[:date]} type="date" label={gettext("Due by")} required />
        <.input field={@form[:from_date]} type="date" label={gettext("Not before (optional)")} />
      </div>
      <div
        :if={@form[:deadline].value in ["departure", "day"]}
        class="grid grid-cols-1 gap-2 sm:grid-cols-3"
      >
        <.input
          :if={@form[:deadline].value == "day"}
          field={@form[:day_id]}
          type="select"
          label={gettext("Trip day")}
          prompt={gettext("Choose a day")}
          options={Enum.map(@trip.days, &{Labels.day_heading(@trip, &1.position), &1.id})}
          required
        />
        <.input
          field={@form[:days_before]}
          type="number"
          min="0"
          max="730"
          label={
            if @form[:deadline].value == "day",
              do: gettext("Days before that day"),
              else: gettext("Days before departure")
          }
          required
        />
        <.input
          field={@form[:from_days_before]}
          type="number"
          min="0"
          max="730"
          label={gettext("Not before: days before (optional)")}
        />
      </div>
      <div class="flex gap-2">
        <button class="btn btn-primary btn-sm">{gettext("Save")}</button>
        <button type="button" phx-click="checklist_cancel" class="btn btn-ghost btn-sm">
          {gettext("Cancel")}
        </button>
      </div>
    </.form>
    """
  end

  defp deadline_options do
    [
      {gettext("None"), ""},
      {gettext("On a date"), "date"},
      {gettext("Days before departure"), "departure"},
      {gettext("Days before a trip day"), "day"}
    ]
  end

  # Suggestions, so a category is typed the same way each time.
  defp categories(%{items: rows}),
    do: rows |> Enum.map(fn {item, _due, _status} -> item.category end) |> Enum.uniq()

  defp due_in({_opens, due}, today) do
    case Date.diff(due, today) do
      0 -> gettext("Due today")
      days -> ngettext("Due in %{count} day", "Due in %{count} days", days)
    end
  end

  @doc """
  An item's deadline in words, then in dates: "30 days before departure · by
  19/02/2030", "From 20 to 3 days before Day 2 · 03/03/2030 – 20/03/2030",
  "By 15/02/2030". A relative deadline without dates says why.
  """
  def deadline(%Trip{} = trip, %ChecklistItem{} = item, due) do
    [rule(trip, item), dates(item, due)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  # Whole sentences per anchor: the words around it change with it.
  defp rule(_trip, %ChecklistItem{deadline: "date"}), do: nil
  defp rule(_trip, %ChecklistItem{deadline: "departure"} = item), do: departure_rule(item)

  defp rule(%Trip{days: days}, %ChecklistItem{day_id: day_id} = item) do
    case Enum.find(days, &(&1.id == day_id)) do
      nil -> removed_day_rule(item)
      day -> day_rule(item, day.position)
    end
  end

  defp departure_rule(%ChecklistItem{from_days_before: from, days_before: until})
       when is_integer(from),
       do: gettext("From %{from} to %{until} days before departure", from: from, until: until)

  defp departure_rule(%ChecklistItem{days_before: 0}), do: gettext("On the departure day")

  defp departure_rule(%ChecklistItem{days_before: days}),
    do: ngettext("%{count} day before departure", "%{count} days before departure", days)

  defp day_rule(%ChecklistItem{from_days_before: from, days_before: until}, n)
       when is_integer(from),
       do:
         gettext("From %{from} to %{until} days before Day %{n}", from: from, until: until, n: n)

  defp day_rule(%ChecklistItem{days_before: 0}, n), do: gettext("On Day %{n}", n: n)

  defp day_rule(%ChecklistItem{days_before: days}, n),
    do: ngettext("%{count} day before Day %{n}", "%{count} days before Day %{n}", days, n: n)

  defp removed_day_rule(%ChecklistItem{from_days_before: from, days_before: until})
       when is_integer(from),
       do:
         gettext("From %{from} to %{until} days before a day that was removed",
           from: from,
           until: until
         )

  defp removed_day_rule(%ChecklistItem{days_before: 0}), do: gettext("On a day that was removed")

  defp removed_day_rule(%ChecklistItem{days_before: days}),
    do:
      ngettext(
        "%{count} day before a day that was removed",
        "%{count} days before a day that was removed",
        days
      )

  defp dates(_item, :day_removed), do: nil
  defp dates(_item, :no_departure), do: gettext("dates once the departure is decided")

  defp dates(%ChecklistItem{deadline: "date"}, {nil, due}),
    do: gettext("By %{date}", date: Labels.date(due))

  defp dates(_item, {nil, due}), do: gettext("by %{date}", date: Labels.date(due))

  defp dates(_item, {opens, due}),
    do: gettext("%{from} – %{until}", from: Labels.date(opens), until: Labels.date(due))
end
