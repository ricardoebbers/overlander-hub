defmodule OverlanderWeb.TripLive.Index do
  @moduledoc "Owner's list of trips, with a form for a new one and an import from a file or pasted text."
  use OverlanderWeb, :live_view

  alias Overlander.Trips
  alias Overlander.Trips.Trip
  alias OverlanderWeb.TripLive.Labels

  # Same limit for a chosen file and for pasted text.
  @max_bytes 2_000_000

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Trips"))
     |> assign(form: to_form(Trips.change_trip(%Trip{})))
     |> assign(import_form: to_form(%{}, as: :import), import_problems: [])
     |> allow_upload(:trip_file, accept: ~w(.json), max_entries: 1, max_file_size: @max_bytes)
     |> load()}
  end

  @impl true
  def handle_event("validate_import", params, socket),
    do: {:noreply, assign(socket, import_form: import_form(params), import_problems: [])}

  # Lets the owner switch from a chosen file to pasted text.
  def handle_event("remove_import_file", %{"ref" => ref}, socket),
    do: {:noreply, socket |> cancel_upload(:trip_file, ref) |> assign(import_problems: [])}

  # A chosen file or pasted text, never both, so the one imported is never a guess.
  def handle_event("import", params, socket) do
    scope = socket.assigns.current_scope
    text = pasted(params)
    socket = assign(socket, import_form: import_form(params))

    case {socket.assigns.uploads.trip_file.entries, String.trim(text)} do
      {[], ""} ->
        refused(socket, gettext("Choose a file or paste its text."))

      {[_ | _], pasted} when pasted != "" ->
        refused(socket, gettext("Choose a file or paste its text, not both."))

      {[], _} ->
        imported(socket, [import_text(scope, text)])

      {_, ""} ->
        imported(
          socket,
          consume_uploaded_entries(socket, :trip_file, fn %{path: path}, _entry ->
            {:ok, import_json(scope, File.read!(path), gettext("The file is not valid JSON."))}
          end)
        )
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

  defp imported(socket, results) do
    case results do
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

  defp refused(socket, problem), do: {:noreply, assign(socket, import_problems: [problem])}

  defp import_form(params), do: to_form(%{"text" => pasted(params)}, as: :import)

  # Event params come from the browser: anything but a string counts as nothing pasted.
  defp pasted(%{"import" => %{"text" => text}}) when is_binary(text), do: text
  defp pasted(_params), do: ""

  defp load(socket), do: assign(socket, trips: Trips.list_trips(socket.assigns.current_scope))

  defp import_text(_scope, text) when byte_size(text) > @max_bytes,
    do: {:error, [gettext("The pasted text is larger than 2 MB.")]}

  defp import_text(scope, text),
    do: import_json(scope, text, gettext("The pasted text is not valid JSON."))

  defp import_json(scope, json, not_json) do
    case JSON.decode(json) do
      {:ok, export} -> Trips.import_trip(scope, export)
      {:error, _reason} -> {:error, [not_json]}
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
      <.header>{gettext("Trips")}</.header>

      <ul id="trips" class="divide-y">
        <li
          :for={trip <- @trips}
          id={"trip-#{trip.id}"}
          class="py-2 flex flex-wrap items-center gap-2"
        >
          <.link
            navigate={~p"/trips/#{trip.id}"}
            class="link inline-flex min-h-11 flex-1 items-center font-medium"
          >{trip.name}</.link>
          <span class="text-sm text-muted">{Labels.departure(trip)}</span>
          <.status level={Labels.state_level(trip.state)}>{Labels.state(trip.state)}</.status>
        </li>
      </ul>
      <p :if={@trips == []} class="text-muted">{gettext("No trips yet.")}</p>

      <section id="plan-trip" class="rounded border p-4 space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Plan a trip")}</h2>
        <p>
          {gettext(
            "From an origin and a destination: the road, the towns to sleep in and the days are proposed for you to review before anything is saved."
          )}
        </p>
        <.link id="plan-trip-link" navigate={~p"/trips/plan"} class="btn btn-primary">
          {gettext("Plan from origin and destination")}
        </.link>
      </section>

      <section class="rounded border p-4 space-y-4">
        <h2 class="text-xl font-semibold">{gettext("New trip")}</h2>
        <.form for={@form} id="new-trip-form" phx-submit="create" class="space-y-2">
          <.input field={@form[:name]} label={gettext("Name")} required />
          <%!-- Read before the date it is about; a hint on one field of the row would push it down. --%>
          <p id="new-trip-date-hint" class="pt-2 text-sm text-muted">
            {gettext("The date can stay blank until it is decided.")}
          </p>
          <div class="grid grid-cols-1 sm:grid-cols-3 gap-2">
            <.input
              field={@form[:departure_date]}
              type="date"
              label={gettext("Departure date")}
              aria-describedby="new-trip-date-hint"
            />
            <.input field={@form[:departure_time]} type="time" label={gettext("Departure time")} />
            <.input
              field={@form[:time_zone]}
              type="time_zone"
              label={gettext("Time zone at the origin")}
            />
          </div>
          <button class="btn btn-primary">{gettext("Create trip")}</button>
        </.form>
      </section>

      <section id="import-trip" class="rounded border p-4 space-y-4">
        <h2 class="text-xl font-semibold">{gettext("Import a trip")}</h2>
        <p class="text-sm text-muted">
          {gettext(
            "A JSON file exported from a trip page, or its text pasted below, becomes a new trip. If anything in it is wrong, nothing is imported."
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
          <.error :for={message <- upload_messages(@uploads.trip_file)}>{message}</.error>
          <button
            :for={entry <- @uploads.trip_file.entries}
            type="button"
            id="import-file-remove"
            class="btn btn-sm"
            phx-click="remove_import_file"
            phx-value-ref={entry.ref}
            aria-label={gettext("Remove the file %{name}", name: entry.client_name)}
          >
            {gettext("Remove file")}
          </button>
          <.input
            field={@import_form[:text]}
            type="textarea"
            label={gettext("Or paste the file's text")}
            rows="4"
            phx-debounce="blur"
          />
          <button
            id="import-trip-button"
            class="btn"
            disabled={upload_messages(@uploads.trip_file) != []}
          >
            {gettext("Import")}
          </button>
        </.form>
        <div
          :if={@import_problems != []}
          id="import-problems"
          role="alert"
          class="text-sm text-error"
        >
          <p class="font-medium">{gettext("The trip was not imported. Nothing was changed.")}</p>
          <ul class="list-disc pl-5 break-all">
            <li :for={problem <- Enum.take(@import_problems, 10)}>{problem}</li>
          </ul>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
