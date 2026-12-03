// The trip editor's map of the whole trip, day by day (#114). data-map holds
// the days ([{id, n, label, lines, stops, end}], see
// OverlanderWeb.TripLive.TripMap.data/1) and data-selected the day picked, if
// any. Neighbouring days alternate colour and solid or dashed lines; a stay is
// a square numbered by the days that sleep there, a day without one ends in a
// numbered circle. Tapping a day picks it and brings its card into view; a
// picked day is drawn on top and the others fade. The view moves to the picked
// day (or the whole trip) when the pick changes or a button asks for it
// ("trip-map:show", detail {id}), not when the data changes, so a road
// arriving or an edit keeps the person's panning.
import {layerGroup, marker, divIcon, polyline, circleMarker, latLngBounds} from "../vendor/leaflet/leaflet-src.esm.js"
import {osmMap, casing} from "./stop_map_hook"

// Theme tokens (ADR 0014), so both looks keep their contrast; the legend uses the same.
const looks = [
  {line: "stroke-primary", dot: "fill-primary stroke-base-100", end: "bg-primary text-primary-content"},
  {line: "stroke-base-content", dot: "fill-base-content stroke-base-100", end: "bg-base-content text-base-100", dash: "8 8"},
]

// Leaflet places a marker with `transform` and makes it a block, so the look
// goes on a span inside it.
const span = (className, content = "") => {
  const el = document.createElement("span")
  el.className = className
  // The owner's text: a text node, never HTML.
  el.textContent = content
  return el
}
// One per marker: Leaflet appends an element given as `html`, so a shared one
// would move from marker to marker and only the last crossing would show it.
const border = () =>
  divIcon({
    className: "",
    html: span("block size-full rotate-45 border-2 border-base-content bg-warning"),
    iconSize: [16, 16],
  })
const end = "flex size-full items-center justify-center text-xs font-bold border-2 border-base-100"
const same = (a, b) => a[0] === b[0] && a[1] === b[1]

export const TripMap = {
  mounted() {
    this.map = osmMap(this.el)
    this.layers = layerGroup().addTo(this.map)
    this.points = new Map()
    // A day's card or "Whole trip" asks to show it here, even when already picked.
    this.el.addEventListener("trip-map:show", ({detail}) => {
      this.el.closest("section").scrollIntoView({block: "start"})
      this.fit(detail?.id ?? null)
    })
    this.draw()
  },

  updated() {
    this.draw()
  },

  draw() {
    const {map, selected} = this.el.dataset
    if (map === this.drawnMap && selected === this.drawnSelected) return
    const picked = selected ? Number(selected) : null
    // Not again for a pick a button already showed.
    const refit =
      this.drawnMap === undefined || this.points.size === 0 || (selected !== this.drawnSelected && picked !== this.fitted)
    this.drawnMap = map
    this.drawnSelected = selected
    const days = JSON.parse(map)
    this.layers.clearLayers()
    this.points.clear()

    // Days with something drawn alternate looks, so a day with nothing between
    // two others does not give them the same one.
    const drawn = days.filter((d) => d.lines.length > 0 || d.stops.length > 0 || d.end)
    // Where the picked day sleeps stays bright, though the stay's square is
    // the first night's.
    const sleeps = days.find((d) => d.id === picked)?.end?.at
    // The picked day last, so it is drawn on top.
    const order = [...drawn.filter((d) => d.id !== picked), ...drawn.filter((d) => d.id === picked)]
    const weight = (day) => (day.id === picked ? 6 : 4)
    const opacity = (day) => (picked !== null && day.id !== picked ? 0.3 : 0.85)
    // Every casing first, so none covers another day's line.
    order.forEach((day) => day.lines.forEach((line) => casing(line, weight(day), opacity(day)).addTo(this.layers)))
    order.forEach((day) => {
      const look = looks[drawn.indexOf(day) % 2]
      const faded = picked !== null && day.id !== picked
      const pick = () => {
        this.pushEvent("map_day", {id: day.id})
        // Zoomed here too, as the pick may already be this day.
        this.fit(day.id)
        document.getElementById(`day-${day.id}`)?.scrollIntoView({block: "start"})
      }
      const add = (layer, tip) => layer.bindTooltip(span("", tip), {sticky: true}).on("click", pick).addTo(this.layers)
      const points = []

      day.lines.forEach((line) => {
        add(polyline(line, {className: look.line, dashArray: look.dash, weight: weight(day), opacity: opacity(day)}), day.label)
        points.push(...line)
      })
      day.stops.forEach((stop) => {
        const layer = stop.border
          ? marker(stop.at, {icon: border(), keyboard: false, opacity: faded ? 0.4 : 1, zIndexOffset: 500})
          : circleMarker(stop.at, {radius: 5, weight: 2, className: look.dot, fillOpacity: faded ? 0.3 : 1, opacity: faded ? 0.3 : 1})
        add(layer, stop.text)
        points.push(stop.at)
      })
      // No number on the later nights of a stay: the first night's square has them all.
      if (day.end?.number) {
        const {at, text, stay, number} = day.end
        const width = Math.max(24, 8 + 7 * number.length)
        // Beside a border crossing at the same place, so both show.
        const beside = day.stops.some((s) => s.border && same(s.at, at))
        const icon = divIcon({
          className: "",
          html: span(`${end} ${look.end} ${stay ? "rounded-sm" : "rounded-full"}`, number),
          iconSize: [width, 24],
          iconAnchor: beside ? [-6, 30] : [width / 2, 12],
        })
        // Keyboard users pick days with the cards' buttons; these markers stay out of the tab order.
        const bright = !faded || (sleeps && same(sleeps, at))
        add(marker(at, {icon, keyboard: false, opacity: bright ? 1 : 0.4, zIndexOffset: day.id === picked ? 1000 : 0}), text)
      }
      if (day.end) points.push(day.end.at)
      if (points.length > 0) this.points.set(day.id, points)
    })

    if (refit) this.fit(picked)
  },

  // The picked day, or the whole trip when none (or it has nothing drawn).
  // Not animated: a button's fit and the pick's redraw come moments apart, and
  // Leaflet drops a zoom asked for mid-animation, leaving lines drawn later
  // clipped to the old view.
  fit(day) {
    this.fitted = day
    const view = this.points.get(day) ?? [...this.points.values()].flat()
    if (view.length === 0) this.map.setView([0, 0], 1, {animate: false})
    else if (view.length === 1) this.map.setView(view[0], 13, {animate: false})
    else this.map.fitBounds(latLngBounds(view), {padding: [24, 24], maxZoom: 15, animate: false})
  },

  destroyed() {
    this.map.remove()
  },
}
