defmodule OverlanderWeb.HomeLive do
  @moduledoc "Landing page after sign-in. The reader dashboard will live here."
  use OverlanderWeb, :live_view

  alias Overlander.Accounts.Scope

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: gettext("Home"))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">
        {gettext("Hello, %{name}", name: @current_scope.user.name)}
      </h1>
      <p class="text-zinc-500">{gettext("The trip dashboard is still being built.")}</p>
      <ul :if={Scope.owner?(@current_scope)} class="list-disc pl-5">
        <li><.link navigate={~p"/viagens"} class="link">{gettext("Trips")}</.link></li>
        <li><.link navigate={~p"/saude"} class="link">{gettext("Source health")}</.link></li>
        <li><.link navigate={~p"/pessoas"} class="link">{gettext("People and invites")}</.link></li>
      </ul>
    </Layouts.app>
    """
  end
end
