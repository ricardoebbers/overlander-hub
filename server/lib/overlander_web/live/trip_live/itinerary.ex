defmodule OverlanderWeb.TripLive.Itinerary do
  @moduledoc """
  The trip as a printed itinerary, for when there is no signal: only shown when
  the trip page is printed or saved as PDF from the browser (`print:block`),
  while the editor around it is `print:hidden`.
  """
  use OverlanderWeb, :html

  alias Overlander.Trips.{Contact, Road, Trip}
  alias OverlanderWeb.TripLive.Labels

  attr :trip, Trip, required: true
  attr :today, Date, required: true, doc: "the date a road's information is aged on"
  attr :waits, :map, required: true, doc: "the border days' expected waits, `BorderWait.days/1`"

  def itinerary(assigns) do
    ~H"""
    <article id="itinerary" class="hidden print:block text-black text-sm break-words space-y-3">
      <header>
        <h1 class="text-xl font-semibold">{@trip.name}</h1>
        <p>{Labels.departure(@trip)}</p>
        <p id="itinerary-as-of" class="text-xs">{as_of(@trip)}</p>
      </header>

      <section
        :for={day <- @trip.days}
        id={"itinerary-day-#{day.id}"}
        class="border-t pt-2 space-y-1 break-inside-avoid"
      >
        <h2 class="font-semibold">
          {Labels.day_heading(@trip, day.position)}<span :if={day.title}> · {day.title}</span>
          <span :if={day.is_border_day} class="uppercase">· {gettext("Border day")}</span>
          <span :if={Labels.day_zone(@trip, day)}>· {Labels.day_zone(@trip, day)}</span>
        </h2>
        <p :if={@waits[day.id]} id={"itinerary-wait-#{day.id}"}>
          {gettext("Expected wait at the border")}: {Labels.wait(@waits[day.id].level)}
          <span :if={@waits[day.id].reasons != []}>
            ({Enum.map_join(@waits[day.id].reasons, "; ", &Labels.wait_reason/1)})
          </span>
          · {Labels.wait_as_of(@trip)}
        </p>
        <p :if={Labels.driving(@trip, day)}>{Labels.driving(@trip, day)}</p>
        <ol :if={day.legs != []} class="list-decimal pl-5">
          <li :for={leg <- day.legs}>
            {leg.name}
            <ul :if={leg.stops != []} class="list-disc pl-5">
              <li :for={stop <- leg.stops}>{Labels.kind(stop.kind)}: {stop.name}</li>
            </ul>
          </li>
        </ol>
        <div :if={day.roads != []} id={"itinerary-roads-#{day.id}"}>
          <p class="font-medium">{Labels.day_roads(Road.worst(day.roads))}</p>
          <ol class="list-decimal pl-5">
            <li :for={road <- day.roads}>
              {Enum.join(
                Enum.reject(
                  [
                    road.name,
                    Labels.road_state(road.state),
                    Labels.road_facts(road),
                    Labels.road_checked(road),
                    Road.check_again?(road, @trip.road_check_days, @today) &&
                      Labels.check_again(@trip, road),
                    road.notes
                  ],
                  &(&1 in [nil, false, ""])
                ),
                " · "
              )}
              <ul :if={road.sources != []} class="list-none">
                <li :for={url <- road.sources}>{url}</li>
              </ul>
            </li>
          </ol>
        </div>
        <div :if={day.lodging} id={"itinerary-lodging-#{day.lodging.id}"}>
          <p class="font-medium">{gettext("Lodging")}: {day.lodging.name}</p>
          <p>{Labels.stay(@trip, day.position, day.lodging)}</p>
          <p :if={day.lodging.address}>{day.lodging.address}</p>
          <p :if={day.lodging.phone}>{gettext("Telephone")}: {day.lodging.phone}</p>
          <p :if={day.lodging.pet_policy}>{gettext("Pets")}: {day.lodging.pet_policy}</p>
          <p :if={day.lodging.parking}>{gettext("Parking")}: {day.lodging.parking}</p>
        </div>
        <p :if={day.notes} class="whitespace-pre-line">{day.notes}</p>
      </section>

      <section :if={@trip.contacts != []} id="itinerary-contacts" class="border-t pt-2 space-y-1">
        <h2 class="font-semibold">{gettext("Contacts")}</h2>
        <div
          :for={{category, contacts} <- contact_groups(@trip.contacts)}
          id={"itinerary-contacts-#{category}"}
          class="break-inside-avoid"
        >
          <h3 class="font-medium">{Labels.category(category)}</h3>
          <ul class="list-disc pl-5">
            <li :for={contact <- contacts}>
              {Enum.join(
                Enum.reject(
                  [contact.name, contact.phone, contact.city, contact.country, contact.notes],
                  &is_nil/1
                ),
                " · "
              )}
            </li>
          </ul>
        </div>
      </section>

      <section :if={@trip.documents != []} id="itinerary-documents" class="border-t pt-2 space-y-1">
        <h2 class="font-semibold">{gettext("Documents")}</h2>
        <ul class="list-disc pl-5">
          <li :for={document <- @trip.documents}>
            {Enum.join(
              Enum.reject(
                [
                  document.kind,
                  document.owner_name || Labels.document_owner(document.owner),
                  document.valid_until &&
                    gettext("valid until %{date}", date: Labels.date(document.valid_until)),
                  document.physical_location &&
                    gettext("paper copy: %{place}", place: document.physical_location)
                ],
                &is_nil/1
              ),
              " · "
            )}
          </li>
        </ul>
      </section>
    </article>
    """
  end

  # The moment the page read the trip (mount, reconnect, or an edit here), which
  # is when what the paper shows was true; a tab left open prints its older time.
  defp as_of(%Trip{} = trip) do
    now =
      case DateTime.now(trip.time_zone) do
        {:ok, now} -> now
        {:error, _} -> DateTime.utc_now()
      end

    gettext("Itinerary as of %{when} (%{zone})",
      when: Labels.date(DateTime.to_date(now)) <> " " <> Calendar.strftime(now, "%H:%M"),
      zone: now.time_zone
    )
  end

  # In the order of the contact form's kinds.
  defp contact_groups(contacts) do
    groups = Enum.group_by(contacts, & &1.category)
    for category <- Contact.categories(), groups[category], do: {category, groups[category]}
  end
end
