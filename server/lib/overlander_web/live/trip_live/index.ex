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
     |> assign(import_form: to_form(%{}, as: :import), import_problems: [])
     |> allow_upload(:trip_file, accept: ~w(.json), max_entries: 1, max_file_size: 2_000_000)
     |> load()}
  end

  @impl true
  def handle_event("validate_import", _params, socket),
    do: {:noreply, assign(socket, import_problems: [])}

  def handle_event("import", _params, socket) do
    scope = socket.assigns.current_scope

    consume_uploaded_entries(socket, :trip_file, fn %{path: path}, _entry ->
      {:ok, import_file(scope, File.read!(path))}
    end)
    |> case do
      [{:ok, trip}] ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Trip imported."))
         |> push_navigate(to: ~p"/trips/#{trip.id}")}

      [{:error, :forbidden}] ->
        {:noreply, push_navigate(socket, to: ~p"/")}

      [{:error, problems}] ->
        {:noreply, assign(socket, import_problems: problems)}

      [] ->
        {:noreply, socket}
    end
  end

  def handle_event("create", %{"trip" => params}, socket) do
    case Trips.create_trip(socket.assigns.current_scope, params) do
      {:ok, trip} ->
        {:noreply, push_navigate(socket, to: ~p"/trips/#{trip.id}")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(cs))}
    end
  end

  defp load(socket), do: assign(socket, trips: Trips.list_trips(socket.assigns.current_scope))

  defp import_file(scope, json) do
    case JSON.decode(json) do
      {:ok, export} -> Trips.import_trip(scope, export)
      {:error, _reason} -> {:error, [gettext("The file is not valid JSON.")]}
    end
  end

  defp upload_messages(upload) do
    (upload_errors(upload) ++ Enum.flat_map(upload.entries, &upload_errors(upload, &1)))
    |> Enum.map(&upload_error/1)
  end

  defp upload_error(:too_large), do: gettext("The file is larger than 2 MB.")
  defp upload_error(:not_accepted), do: gettext("Choose a .json file.")
  defp upload_error(:too_many_files), do: gettext("Choose one file.")
  defp upload_error(other), do: to_string(other)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <h1 class="text-2xl font-semibold">{gettext("Trips")}</h1>

      <ul id="trips" class="divide-y">
        <li :for={trip <- @trips} id={"trip-#{trip.id}"} class="py-2 flex items-center gap-2">
          <.link navigate={~p"/trips/#{trip.id}"} class="flex-1 font-medium link">{trip.name}</.link>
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

      <section id="import-trip" class="rounded border p-3 space-y-2">
        <h2 class="font-semibold">{gettext("Import a trip")}</h2>
        <p class="text-xs text-zinc-500">
          {gettext(
            "A JSON file exported from a trip page becomes a new trip. If anything in the file is wrong, nothing is imported."
          )}
        </p>
        <.form
          for={@import_form}
          id="import-trip-form"
          phx-change="validate_import"
          phx-submit="import"
          class="space-y-2"
        >
          <.live_file_input
            upload={@uploads.trip_file}
            aria-label={gettext("Trip file (JSON)")}
            class="file-input file-input-sm w-full"
          />
          <p :for={message <- upload_messages(@uploads.trip_file)} class="text-sm text-red-600">
            {message}
          </p>
          <button
            id="import-trip-button"
            class="btn"
            disabled={@uploads.trip_file.entries == [] or upload_messages(@uploads.trip_file) != []}
          >
            {gettext("Import")}
          </button>
        </.form>
        <div
          :if={@import_problems != []}
          id="import-problems"
          role="alert"
          class="text-sm text-red-600"
        >
          <p class="font-medium">{gettext("The file was not imported. Nothing was changed.")}</p>
          <ul class="list-disc pl-5 break-all">
            <li :for={problem <- Enum.take(@import_problems, 10)}>{problem}</li>
          </ul>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
