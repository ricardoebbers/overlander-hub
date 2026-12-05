defmodule OverlanderWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as tables, forms, and
  inputs. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The foundation for styling is Tailwind CSS, a utility-first CSS framework,
  augmented with daisyUI, a Tailwind CSS plugin that provides UI components
  and themes. Here are useful references:

    * [daisyUI](https://daisyui.com/docs/intro/) - a good place to get
      started and see the available components.

    * [Tailwind CSS](https://tailwindcss.com) - the foundational framework
      we build on. You will use it for layout, sizing, flexbox, grid, and
      spacing.

    * [Heroicons](https://heroicons.com) - see `icon/1` for usage.

    * [Phoenix.Component](https://phoenix-live-view.hexdocs.pm/Phoenix.Component.html) -
      the component system used by Phoenix. Some components, such as `<.link>`
      and `<.form>`, are defined there.

  """
  use Phoenix.Component
  use Gettext, backend: OverlanderWeb.Gettext

  alias Phoenix.HTML.Form
  alias Phoenix.LiveView.JS

  @doc """
  Renders a flash notice; `Layouts.flash_group/1` places them on the page.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      {@rest}
    >
      <%!-- By night not a block of colour (#231): a dark card in ink, its edge
        and icon in the flash's colour. --%>
      <div class={[
        "alert w-80 sm:w-96 max-w-[calc(100vw-2rem)] text-wrap text-base dark:bg-base-200 dark:text-base-content",
        @kind == :info && "alert-info",
        @kind == :error && "alert-error"
      ]}>
        <.icon
          :if={@kind == :info}
          name="hero-information-circle"
          class="size-5 shrink-0 dark:text-info"
        />
        <.icon
          :if={@kind == :error}
          name="hero-exclamation-circle"
          class="size-5 shrink-0 dark:text-error"
        />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>
          <p>{msg}</p>
        </div>
        <div class="flex-1" />
        <button
          type="button"
          class="group -m-3 flex size-11 shrink-0 cursor-pointer items-center justify-center self-start"
          aria-label={gettext("close")}
        >
          <.icon name="hero-x-mark" class="size-5 opacity-70 group-hover:opacity-100" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled)
  attr :class, :any
  attr :variant, :string, values: ~w(primary)
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    variants = %{"primary" => "btn-primary", nil => "btn-primary btn-soft"}

    assigns =
      assign_new(assigns, :class, fn ->
        ["btn", Map.fetch!(variants, assigns[:variant])]
      end)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  Renders a field the way every form reads it (ADR 0014, forms): the label
  above it, a hint (if any) between the label and the field, and errors
  under it.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values; its
      whole row is the target and its label reads at body size

    * `type="duration"` is minutes (`Overlander.Minutes`), typed and shown
      as hours and minutes ("8:30"); say so in a hint ("such as 8:30")

    * `type="time_zone"` is a select of every IANA time zone

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as radio, are best
  written directly in your templates.

  A number field brings up the phone's number pad (`inputmode`), with a
  decimal separator when its `step` allows fractions.

  ## Examples

  ```heex
  <.input field={@form[:email]} type="email" />
  <.input name="my-input" errors={["oh no!"]} />
  <.input field={@form[:name]} label="Name" hint="As on the passport">
    <:beside><button class="btn">Save</button></:beside>
  </.input>
  ```

  ## Select type

  When using `type="select"`, you must pass the `options` and optionally
  a `value` to mark which option should be preselected.

  ```heex
  <.input field={@form[:user_type]} type="select" options={["Admin": "admin", "User": "user"]} />
  ```

  For more information on what kind of data can be passed to `options` see
  [`options_for_select`](https://phoenix-html.hexdocs.pm/Phoenix.HTML.Form.html#options_for_select/2).
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :hint, :string, default: nil, doc: "help read before the field: under the label"
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local duration email file month number password
               search select tel text textarea time time_zone url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  slot :beside, doc: "a button on the field's own line, lined up with the field"

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  # The label and hint sit beside the field, not around it, so they need its id.
  def input(%{id: nil, name: name} = assigns) when is_binary(name),
    do: input(assign(assigns, :id, name))

  # Minutes typed and shown as hours and minutes; `Overlander.Minutes` casts them.
  # shortcut: a value out of range is refused in minutes ("less than or equal to 1440"), revisit with #255
  def input(%{type: "duration"} = assigns) do
    assigns
    |> assign(type: "text", value: Overlander.Minutes.format(assigns[:value]))
    |> update(:rest, &Map.put_new(&1, :autocomplete, "off"))
    |> input()
  end

  def input(%{type: "time_zone"} = assigns),
    do: input(assign(assigns, type: "select", options: time_zones(assigns[:value])))

  # The number pad on a phone: digits only, or with a decimal separator.
  def input(%{type: "number", rest: rest} = assigns) when not is_map_key(rest, :inputmode) do
    mode = if rest[:step] in [nil, "1", 1], do: "numeric", else: "decimal"
    input(assign(assigns, :rest, Map.put(rest, :inputmode, mode)))
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div>
      <%!-- The whole row is the target; its label is body text. --%>
      <label for={@id} class="flex min-h-11 w-fit max-w-full cursor-pointer items-center gap-3">
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          aria-describedby={@hint && "#{@id}-hint"}
          class={@class || "checkbox checkbox-sm shrink-0"}
          {@rest}
        />
        <span class="text-base">{@label}</span>
      </label>
      <p :if={@hint} id={"#{@id}-hint"} class="ps-8 text-sm text-muted">{@hint}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="mb-2">
      <.label_and_hint id={@id} label={@label} hint={@hint} />
      <div class={@beside != [] && "flex flex-wrap gap-2"}>
        <select
          id={@id}
          name={@name}
          aria-describedby={@hint && "#{@id}-hint"}
          class={[
            @class || "w-full select",
            @beside != [] && "flex-1 min-w-[min(12rem,100%)]",
            @errors != [] && (@error_class || "select-error")
          ]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
        {render_slot(@beside)}
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="mb-2">
      <.label_and_hint id={@id} label={@label} hint={@hint} />
      <textarea
        id={@id}
        name={@name}
        aria-describedby={@hint && "#{@id}-hint"}
        class={[
          @class || "w-full textarea",
          @errors != [] && (@error_class || "textarea-error")
        ]}
        {@rest}
      >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class="mb-2">
      <.label_and_hint id={@id} label={@label} hint={@hint} />
      <div class={@beside != [] && "flex flex-wrap gap-2"}>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          aria-describedby={@hint && "#{@id}-hint"}
          class={[
            @class || "w-full input",
            @beside != [] && "flex-1 min-w-[min(12rem,100%)]",
            @errors != [] && (@error_class || "input-error")
          ]}
          {@rest}
        />
        {render_slot(@beside)}
      </div>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  attr :id, :any, required: true
  attr :label, :string, required: true
  attr :hint, :string, required: true

  defp label_and_hint(assigns) do
    ~H"""
    <label :if={@label} for={@id} class="mb-1 block text-sm font-medium">{@label}</label>
    <p :if={@hint} id={"#{@id}-hint"} class="mb-2 text-sm text-muted">{@hint}</p>
    """
  end

  # Every zone in the IANA database, from the copy the tz library compiles
  # (it offers no list of its own), read when this module compiles.
  # shortcut: relies on tz's priv layout and lists bare names A to Z, revisit with #254
  @tz_dir :tz
          |> :code.priv_dir()
          |> Path.join("tzdata*")
          |> Path.wildcard()
          |> Enum.max(fn -> raise "no tzdata* directory in the tz library's priv (see #254)" end)
  @tz_files for region <- ~w(africa antarctica asia australasia etcetera europe northamerica
                             southamerica),
                do: Path.join(@tz_dir, region)
  for file <- [Path.join(@tz_dir, "backward") | @tz_files], do: @external_resource(file)

  @time_zones for(
                file <- @tz_files,
                line <- File.stream!(file),
                [_, zone] <- [Regex.run(~r/^Zone\s+(\S+)/, line)],
                do: zone
              )

  # Plus the one place per country that zone.tab used to list and that is now
  # a link to a zone with the same clock (Europe/Amsterdam to Europe/Brussels):
  # still the name people look for. Old spellings and aliases stay out.
  @time_zones @tz_dir
              |> Path.join("backward")
              |> File.read!()
              |> String.split("# Pre-2013 practice")
              |> Enum.at(1, "")
              |> String.split("\n# Non-zone.tab")
              |> hd()
              |> then(&Regex.scan(~r/^Link\s+\S+\s+(\S+)/m, &1, capture: :all_but_first))
              |> List.flatten()
              |> Enum.concat(@time_zones)
              |> Enum.sort()

  # The options of a time zone select; a zone the list lacks (an older name
  # such as "UTC" that the database still accepts) comes first, so saving
  # the form keeps it.
  defp time_zones(current) do
    if current in [nil, ""] or current in @time_zones,
      do: @time_zones,
      else: [current | @time_zones]
  end

  @doc """
  Renders an error message: an icon and the words in the error colour. Used by
  inputs for form errors and by the passkey pages for a ceremony that failed.

  ## Examples

      <.error id="login-error" role="alert">{@error}</.error>
  """
  attr :rest, :global
  slot :inner_block, required: true

  def error(assigns) do
    ~H"""
    <p class="mt-1.5 flex gap-2 items-center text-sm text-error" {@rest}>
      <.icon name="hero-exclamation-circle" class="size-5 shrink-0" />
      <span>{render_slot(@inner_block)}</span>
    </p>
    """
  end

  @doc """
  Renders a status: an icon, the words in the slot and a colour for a health
  level (ADR 0014). Green, yellow and red are filled; grey (off or never seen)
  is an outline, so it differs from green by shape too. The icon and the words
  carry the meaning; the colour only adds to it. Only a status takes the status
  colours; a fact is `tag/1` (ADR 0014, #230).

  ## Examples

      <.status level={:red}>{gettext("Stopped")}</.status>
      <.status level={:yellow} icon="hero-signal-slash-mini">{gettext("Not reached")}</.status>
  """
  attr :level, :atom, required: true, values: [:green, :yellow, :red, :grey]

  attr :icon, :string,
    default: nil,
    values: [nil, "hero-signal-slash-mini"],
    doc: "in place of the level's icon: a service that did not answer"

  attr :class, :any, default: nil, doc: "extra classes, e.g. a larger text size"
  slot :inner_block, required: true

  def status(assigns) do
    ~H"""
    <span class={[
      "badge h-auto min-h-6 gap-1.5 py-0.5 text-left font-semibold",
      status_look(@level),
      @class
    ]}>
      <.icon name={@icon || status_icon(@level)} class="size-4 shrink-0" />
      <span>{render_slot(@inner_block)}</span>
    </span>
    """
  end

  defp status_look(:green), do: "badge-success"
  defp status_look(:yellow), do: "badge-warning"
  defp status_look(:red), do: "badge-error"
  defp status_look(:grey), do: "border-base-content/50 bg-transparent text-muted"

  defp status_icon(:green), do: "hero-check-circle-mini"
  defp status_icon(:yellow), do: "hero-clock-mini"
  defp status_icon(:red), do: "hero-x-circle-mini"
  defp status_icon(:grey), do: "hero-minus-circle"

  @doc """
  Renders a glance page's band (ADR 0014, glance pages): the page's state in
  one sentence, as a large `status/1` in a frame of the same colour, first on
  the page. What it is about and the next step go in the slot.

  ## Examples

      <.band id="health-band" level={:red} title={gettext("Problem: sources stopped sending")}>
        <p>{gettext("Stopped: %{names}", names: "Car hub")}</p>
      </.band>
  """
  attr :id, :string, required: true
  attr :level, :atom, required: true, values: [:green, :yellow, :red, :grey]
  attr :title, :string, required: true
  attr :rest, :global
  slot :inner_block

  def band(assigns) do
    ~H"""
    <section
      id={@id}
      role="status"
      data-level={@level}
      class={["rounded-box border-2 p-4 space-y-2", band_edge(@level)]}
      {@rest}
    >
      <p>
        <.status level={@level} class="text-lg">{@title}</.status>
      </p>
      {render_slot(@inner_block)}
    </section>
    """
  end

  # An edge, not a fill: by night no large area is lit (ADR 0014, #231).
  defp band_edge(:green), do: "border-success"
  defp band_edge(:yellow), do: "border-warning"
  defp band_edge(:red), do: "border-error"
  defp band_edge(:grey), do: "border-base-content/50"

  @doc """
  Renders one source's tile, the same on home and `/health`: its title, its
  status, its figure and the age of its last reading. Without a figure (never
  seen, late, stopped) the status alone says why, once; a source never seen
  has no age either. A reason and the next step go in the slot.
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :tile, Overlander.Health.Tile, required: true, doc: "a judged tile (with a level)"
  attr :class, :any, default: nil
  slot :inner_block

  def source_tile(assigns) do
    ~H"""
    <li
      id={@id}
      data-status={@tile.status}
      data-level={@tile.level}
      class={["@container rounded-box border p-4", @class]}
    >
      <%!-- A tile across the row (20 rem or more) puts title and status on one
        line. A narrower one, two to a phone's row, stacks them, 4 px apart,
        with its figure a size smaller so "87 km/h" stays on one line: four of
        them still fit a phone's first screen under the band. --%>
      <div class="space-y-1 @xs:space-y-2">
        <div class="flex flex-col items-start gap-1 @xs:flex-row @xs:flex-wrap @xs:items-center @xs:justify-between @xs:gap-2">
          <p class="text-lg font-semibold break-words">{@title}</p>
          <.status level={@tile.level}>{level_word(@tile)}</.status>
        </div>
        <p
          :if={@tile.headline}
          class="text-3xl/none @xs:text-4xl font-semibold tabular-nums break-words"
        >
          {@tile.headline}
        </p>
        <p :if={@tile.age_seconds} class="text-sm text-muted tabular-nums">
          {seen_ago(@tile.age_seconds)}
        </p>
        {render_slot(@inner_block)}
      </div>
    </li>
    """
  end

  defp level_word(%{level: :green}), do: gettext("OK")
  defp level_word(%{level: :yellow}), do: gettext("Late")
  defp level_word(%{level: :red}), do: gettext("Stopped")
  defp level_word(%{reason: :off}), do: gettext("Off")
  defp level_word(%{reason: :no_data}), do: gettext("Never seen")

  defp seen_ago(secs) when secs < 60, do: gettext("seen %{n} s ago", n: secs)
  defp seen_ago(secs) when secs < 3600, do: gettext("seen %{n} min ago", n: div(secs, 60))
  defp seen_ago(secs), do: gettext("seen %{n} h ago", n: div(secs, 3600))

  @doc """
  Renders a tag: a fact of the plan (a border day, a time zone, a stop's kind,
  a stay) as a neutral pill, outlined and flat, with an icon where one helps.
  It takes no status colour, does not react to a press and is shaped unlike a
  button or a status, so the three are told apart without colour (ADR 0014,
  #230). Its icon is never one of `status/1`'s.

  ## Examples

      <.tag id="border-day-1" icon="hero-flag-mini">{gettext("Border day")}</.tag>
  """
  attr :icon, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def tag(assigns) do
    ~H"""
    <span
      class="badge h-auto min-h-6 gap-1 rounded-full border-base-content/50 bg-transparent py-0.5 text-left text-sm text-current"
      {@rest}
    >
      <.icon :if={@icon} name={@icon} class="size-4 shrink-0" />
      <span>{render_slot(@inner_block)}</span>
    </span>
    """
  end

  @doc """
  Renders a page's header: its one `<h1>` and, optionally, a line under it and
  actions beside it, so page titles look the same everywhere.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[@actions != [] && "flex flex-wrap items-center justify-between gap-x-6 gap-y-2"]}>
      <div class="min-w-0">
        <h1 class="text-2xl sm:text-3xl font-semibold break-words">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="mt-1 max-w-prose">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id">{user.id}</:col>
        <:col :let={user} label="username">{user.username}</:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <table class="table table-zebra">
      <thead>
        <tr>
          <th :for={col <- @col}>{col[:label]}</th>
          <th :if={@action != []}>
            <span class="sr-only">{gettext("Actions")}</span>
          </th>
        </tr>
      </thead>
      <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
        <tr :for={row <- @rows} id={@row_id && @row_id.(row)}>
          <td
            :for={col <- @col}
            phx-click={@row_click && @row_click.(row)}
            class={@row_click && "hover:cursor-pointer"}
          >
            {render_slot(col, @row_item.(row))}
          </td>
          <td :if={@action != []} class="w-0 font-semibold">
            <div class="flex gap-4">
              <%= for action <- @action do %>
                {render_slot(action, @row_item.(row))}
              <% end %>
            </div>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  Renders a data list.

  ## Examples

      <.list>
        <:item title="Title">{@post.title}</:item>
        <:item title="Views">{@post.views}</:item>
      </.list>
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <ul class="list">
      <li :for={item <- @item} class="list-row">
        <div class="list-col-grow">
          <div class="font-bold">{item.title}</div>
          <div>{render_slot(item)}</div>
        </div>
      </li>
    </ul>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles – outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from the `deps/heroicons` directory and bundled within
  your compiled app.css by the plugin in `assets/vendor/heroicons.js`.

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"motion-safe:transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"motion-safe:transition-all ease-in duration-200",
         "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(OverlanderWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(OverlanderWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
