defmodule OverlanderWeb.TripLive.Index do
  @moduledoc "Owner's list of trips, with a form for a new one."
  use OverlanderWeb, :live_view

  alias Overlander.Trips
  alias Overlander.Trips.Trip
  alias OverlanderWeb.TripLive.Labels

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Trips"))
     |> assign(form: to_form(Trips.change_trip(%Trip{})))
     |> load()}
  end

  @impl true
  def handle_event("create", %{"trip" => params}, socket) do
    case Trips.create_trip(socket.assigns.current_scope, params) do
      {:ok, trip} ->
        {:noreply, push_navigate(socket, to: ~p"/viagens/#{trip.id}")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(cs))}
    end
  end

  defp load(socket), do: assign(socket, trips: Trips.list_trips(socket.assigns.current_scope))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">{gettext("Trips")}</h1>

      <ul id="trips" class="divide-y">
        <li :for={trip <- @trips} id={"trip-#{trip.id}"} class="py-2 flex items-center gap-2">
          <.link navigate={~p"/viagens/#{trip.id}"} class="flex-1 font-medium link">{trip.name}</.link>
          <span class="text-xs text-zinc-500">{Labels.departure(trip)}</span>
          <span class="badge badge-sm">{Labels.state(trip.state)}</span>
        </li>
      </ul>
      <p :if={@trips == []} class="text-zinc-500">{gettext("No trips yet.")}</p>

      <section class="rounded border p-3 space-y-2">
        <h2 class="font-semibold">{gettext("New trip")}</h2>
        <.form for={@form} id="new-trip-form" phx-submit="create" class="space-y-2">
          <.input field={@form[:name]} label={gettext("Name")} required />
          <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
            <.input field={@form[:departure_date]} type="date" label={gettext("Departure date")} />
            <.input field={@form[:departure_time]} type="time" label={gettext("Departure time")} />
            <.input field={@form[:time_zone]} label={gettext("Time zone at the origin")} />
          </div>
          <p class="text-xs text-zinc-500">
            {gettext(
              "The date can stay blank until it is decided. The time zone uses the IANA format (e.g. America/Sao_Paulo)."
            )}
          </p>
          <button class="btn btn-primary">{gettext("Create trip")}</button>
        </.form>
      </section>
    </Layouts.app>
    """
  end
end
