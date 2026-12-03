// The trip editor's map of the whole trip, day by day (#114). data-map holds
// the days ([{id, n, label, lines, stops, end}], see
// OverlanderWeb.TripLive.TripMap) and data-selected the day picked, if any.
// Neighbouring days alternate colour and solid or dashed lines; where a day
// ends carries its number, in a square at its stay. Tapping a day picks it and
// brings its card into view; a picked day is drawn on top and the others fade.
// The view moves only when the data or the pick changes.
import {layerGroup, marker, divIcon, polyline, circleMarker, latLngBounds} from "../vendor/leaflet/leaflet-src.esm.js"
import {osmMap} from "./stop_map_hook"

// Theme tokens (ADR 0014), so both looks keep their contrast; the legend uses the same.
const looks = [
  {line: "stroke-primary", dot: "fill-primary stroke-base-100", end: "bg-primary text-primary-content"},
  {line: "stroke-base-content", dot: "fill-base-content stroke-base-100", end: "bg-base-content text-base-100", dash: "8 8"},
]

// Leaflet places a marker with `transform` and makes it a block, so the look
// goes on a span inside it.
const end = "flex size-full items-center justify-center text-xs font-bold border-2 border-base-100"
const border = divIcon({
  className: "",
  html: '<span class="block size-full rotate-45 border-2 border-base-content bg-warning"></span>',
  iconSize: [16, 16],
})

// Names are the owner's text: a text node, never HTML.
const text = (value) => {
  const span = document.createElement("span")
  span.textContent = value
  return span
}

export const TripMap = {
  mounted() {
    this.map = osmMap(this.el)
    this.layers = layerGroup().addTo(this.map)
    // A day's card asks to show it here.
    this.el.addEventListener("trip-map:show", () => this.el.closest("section").scrollIntoView({block: "start"}))
    this.draw()
  },

  updated() {
    this.draw()
  },

  draw() {
    const {map, selected} = this.el.dataset
    if (map === this.drawnMap && selected === this.drawnSelected) return
    this.drawnMap = map
    this.drawnSelected = selected
    const picked = selected ? Number(selected) : null
    const days = JSON.parse(map)
    this.layers.clearLayers()

    const all = []
    let chosen = []
    // The picked day last, so it is drawn on top.
    const order = [...days.filter((d) => d.id !== picked), ...days.filter((d) => d.id === picked)]
    order.forEach((day) => {
      const look = looks[(day.n + 1) % 2]
      const faded = picked !== null && day.id !== picked
      const pick = () => {
        this.pushEvent("map_day", {id: day.id})
        document.getElementById(`day-${day.id}`)?.scrollIntoView({block: "start"})
      }
      const add = (layer) => layer.on("click", pick).addTo(this.layers)
      const points = []

      day.lines.forEach((line) => {
        const style = {className: look.line, dashArray: look.dash, weight: day.id === picked ? 6 : 4, opacity: faded ? 0.3 : 0.85}
        add(polyline(line, style).bindTooltip(text(day.label), {sticky: true}))
        points.push(...line)
      })
      day.stops.forEach((stop) => {
        const layer = stop.border
          ? marker(stop.at, {icon: border, keyboard: false, opacity: faded ? 0.4 : 1})
          : circleMarker(stop.at, {radius: 5, weight: 2, className: look.dot, fillOpacity: faded ? 0.3 : 1, opacity: faded ? 0.3 : 1})
        add(layer.bindTooltip(text(stop.text)))
        points.push(stop.at)
      })
      if (day.end) {
        const icon = divIcon({
          className: "",
          html: `<span class="${end} ${look.end} ${day.end.stay ? "rounded-sm" : "rounded-full"}">${day.n}</span>`,
          iconSize: [24, 24],
        })
        // Keyboard users pick days with the cards' buttons; these markers stay out of the tab order.
        add(marker(day.end.at, {icon, keyboard: false, opacity: faded ? 0.4 : 1, zIndexOffset: day.id === picked ? 1000 : 0}).bindTooltip(text(day.end.text)))
        points.push(day.end.at)
      }

      all.push(...points)
      if (day.id === picked) chosen = points
    })

    const view = chosen.length > 0 ? chosen : all
    if (view.length === 0) this.map.setView([0, 0], 1)
    else if (view.length === 1) this.map.setView(view[0], 13)
    else this.map.fitBounds(latLngBounds(view), {padding: [24, 24], maxZoom: 15})
  },

  destroyed() {
    this.map.remove()
  },
}
