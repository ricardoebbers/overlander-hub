defmodule OverlanderWeb.TripLive.Labels do
  @moduledoc "Portuguese labels and formats shared by the trip pages."

  alias Overlander.Trips.{Stop, Trip}

  @states %{"planned" => "Planejada", "in_progress" => "Em andamento", "finished" => "Encerrada"}
  @kinds %{
    "start" => "Partida",
    "fuel" => "Posto",
    "charger" => "Carregador",
    "rest" => "Descanso",
    "border" => "Fronteira",
    "sight" => "Passeio",
    "lodging" => "Hospedagem",
    "end" => "Chegada"
  }
  @weekdays ~w(seg ter qua qui sex sáb dom)

  def state(state), do: Map.get(@states, state, state)
  def kind(kind), do: Map.get(@kinds, kind, kind)
  def kind_options, do: Enum.map(Stop.kinds(), &{kind(&1), &1})

  @doc ~s|"Saída: 10/05/2026 08:00 (America/Sao_Paulo)" or "Data de saída a definir".|
  def departure(%Trip{departure_date: nil}), do: "Data de saída a definir"

  def departure(%Trip{} = trip) do
    time =
      if trip.departure_time, do: " " <> Calendar.strftime(trip.departure_time, "%H:%M"), else: ""

    "Saída: #{Calendar.strftime(trip.departure_date, "%d/%m/%Y")}#{time} (#{trip.time_zone})"
  end

  @doc ~s|"Dia 3 · qua 12/05", or just "Dia 3" while the departure is undecided.|
  def day_heading(%Trip{} = trip, position) do
    case Trip.day_date(trip, position) do
      nil ->
        "Dia #{position}"

      date ->
        weekday = Enum.at(@weekdays, Date.day_of_week(date) - 1)
        "Dia #{position} · #{weekday} #{Calendar.strftime(date, "%d/%m")}"
    end
  end

  @doc "OpenStreetMap link for a stop."
  def map_url(%{lat: lat, lon: lon}),
    do: "https://www.openstreetmap.org/?mlat=#{lat}&mlon=#{lon}#map=14/#{lat}/#{lon}"
end
