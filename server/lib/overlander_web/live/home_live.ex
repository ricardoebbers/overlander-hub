defmodule OverlanderWeb.HomeLive do
  @moduledoc "Landing page after sign-in. The reader dashboard will live here."
  use OverlanderWeb, :live_view

  alias Overlander.Accounts.Scope

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: "Início")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">Olá, {@current_scope.user.name}</h1>
      <p class="text-zinc-500">O painel da viagem ainda está em construção.</p>
      <ul :if={Scope.owner?(@current_scope)} class="list-disc pl-5">
        <li><.link navigate={~p"/viagens"} class="link">Viagens</.link></li>
        <li><.link navigate={~p"/saude"} class="link">Saúde das fontes</.link></li>
        <li><.link navigate={~p"/pessoas"} class="link">Pessoas e convites</.link></li>
      </ul>
    </Layouts.app>
    """
  end
end
