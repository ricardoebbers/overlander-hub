defmodule OverlanderWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use OverlanderWeb, :html

  alias Overlander.Accounts.Scope

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :wide, :boolean,
    default: false,
    doc: "whether the page may use a laptop's width (the trip editor) instead of one column"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :dock?, Scope.owner?(assigns.current_scope))

    ~H"""
    <header class="navbar print:hidden flex-wrap gap-2 px-4 sm:px-6 lg:px-8 border-b">
      <div class="flex-1">
        <.link navigate={~p"/"} class="inline-flex min-h-11 items-center font-semibold">
          Overlander
        </.link>
      </div>
      <%!-- One <nav> for every width. On a phone the owner's pages sit in a bar at the
        bottom (daisyUI dock), above Leaflet's controls (z-index 1000) and clear of a
        landscape iPhone's notch. The script in the root layout marks the current page. --%>
      <nav>
        <ul class={[
          "flex items-center gap-1",
          @dock? &&
            "max-lg:dock max-lg:@container max-lg:z-1001 max-lg:gap-0 max-lg:border-base-300 max-lg:pl-[max(0.5rem,env(safe-area-inset-left))] max-lg:pr-[max(0.5rem,env(safe-area-inset-right))]"
        ]}>
          <li :for={{path, icon, label, class} <- destinations(@current_scope)} class={class}>
            <%!-- The script's mark survives LiveView re-sending the links. --%>
            <.link
              navigate={path}
              phx-mounted={JS.ignore_attributes("aria-current")}
              class={[
                "flex min-h-11 items-center gap-2 rounded-field px-3 text-sm hover:bg-base-200",
                "aria-[current=page]:bg-primary/10 aria-[current=page]:font-semibold aria-[current=page]:text-primary",
                @dock? &&
                  "max-lg:size-full max-lg:flex-col max-lg:justify-center max-lg:gap-0.5 max-lg:px-1"
              ]}
            >
              <.icon name={icon} class="size-5" />
              <%!-- Six words do not fit a phone's bar narrower than 21em of its own
                text (a 352 px screen at the usual size, any phone with text at
                200 %): then only the icons show and the words stay the links' names. --%>
              <span class={[@dock? && "max-lg:@max-[21em]:sr-only"]}>{label}</span>
            </.link>
          </li>
        </ul>
      </nav>
      <.theme_toggle />
    </header>

    <%!-- Under the header and in view while the page scrolls (above Leaflet's
      controls): a lost socket as one line, shown and hidden by LiveView's
      phx-disconnected/phx-connected, which also add .phx-client-error (no
      socket) or .phx-server-error (the page crashed) to the view; and, on a
      laptop, the flashes below it, wherever the header ends. By night the
      line is dark with an amber rule and icon, not an amber band (#231). --%>
    <div class="sticky top-0 z-1001 print:hidden">
      <p
        id="client-error"
        role="alert"
        class="bg-warning px-4 py-2 text-center text-warning-content dark:border-b-2 dark:border-warning dark:bg-base-200 dark:text-base-content"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("No connection. Reconnecting…")}
        <.icon name="hero-arrow-path" class="ml-1 size-4 motion-safe:animate-spin dark:text-warning" />
      </p>
      <p
        id="server-error"
        role="alert"
        class="bg-warning px-4 py-2 text-center text-warning-content dark:border-b-2 dark:border-warning dark:bg-base-200 dark:text-base-content"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Server error. Reconnecting…")}
        <.icon name="hero-arrow-path" class="ml-1 size-4 motion-safe:animate-spin dark:text-warning" />
      </p>
      <.flash_group flash={@flash} dock={@dock?} />
    </div>

    <main class={[
      "px-4 py-8 sm:px-6 lg:px-8",
      @dock? && "max-lg:pb-[calc(6rem+env(safe-area-inset-bottom))]"
    ]}>
      <div class={["mx-auto space-y-8", if(@wide, do: "max-w-6xl", else: "max-w-2xl")]}>
        {render_slot(@inner_block)}
      </div>
    </main>
    """
  end

  # Where each kind of visitor can go. Below `lg` the owner's people link hides
  # (account leads there) and so does a reader's home link (the brand leads there).
  defp destinations(nil), do: [{~p"/sign-in", "hero-key", gettext("Sign in"), nil}]

  defp destinations(scope) do
    if Scope.owner?(scope) do
      [
        {~p"/", "hero-home", gettext("Home"), nil},
        {~p"/today", "hero-calendar-days", gettext("Today"), nil},
        {~p"/health", "hero-heart", gettext("Health"), nil},
        {~p"/alerts", "hero-bell", gettext("Alerts"), nil},
        {~p"/trips", "hero-map", gettext("Trips"), nil},
        {~p"/people", "hero-users", gettext("People"), "max-lg:hidden"},
        {~p"/account", "hero-user-circle", gettext("Account"), nil}
      ]
    else
      [
        {~p"/", "hero-home", gettext("Home"), "max-lg:hidden"},
        {~p"/account", "hero-user-circle", gettext("Account"), nil}
      ]
    end
  end

  @doc """
  Shows the flash messages clear of the navigation: at the bottom on a phone
  (above the owner's navigation bar); on a laptop at the top right, below the
  positioned element it sits in (in `app/1`, under the header).

  ## Examples

      <div class="sticky top-0">
        <.flash_group flash={@flash} />
      </div>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  attr :dock, :boolean,
    default: false,
    doc: "whether a navigation bar sits at the bottom of a phone"

  def flash_group(assigns) do
    ~H"""
    <div
      id={@id}
      aria-live="polite"
      class={[
        "toast toast-end lg:absolute lg:top-[calc(100%+1rem)] lg:bottom-auto",
        if(@dock,
          do: "max-lg:bottom-[calc(5rem+env(safe-area-inset-bottom))]",
          else: "max-lg:bottom-[calc(1rem+env(safe-area-inset-bottom))]"
        )
      ]}
    >
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load and
  marks the chosen button with `aria-pressed`.
  """
  def theme_toggle(assigns) do
    ~H"""
    <%!-- An edge of ink at 50 %, like every button's (ADR 0014): base-300 alone is
      1.4:1 against the header in both looks. --%>
    <div class="card relative flex flex-row items-center border border-base-content/50 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 motion-safe:transition-[left]" />

      <button
        class="flex size-11 items-center justify-center cursor-pointer"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        aria-label={gettext("System theme")}
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex size-11 items-center justify-center cursor-pointer"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        aria-label={gettext("Day theme")}
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex size-11 items-center justify-center cursor-pointer"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        aria-label={gettext("Night theme")}
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
