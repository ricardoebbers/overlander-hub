// The trip editor's map of the whole trip, day by day (#114). data-map holds
// the days ([{id, n, label, lines, stops, end, state, toll}], see
// OverlanderWeb.TripLive.TripMap.data/1) and data-selected the days in view,
// if any ("12" for a day, "12,13,14" for a part of the trip). data-colour says
// how the lines are coloured: by day (neighbouring days alternate colour and
// solid or dashed lines), by the day's worst road state, or by toll (#123).
// data-places holds the places of the layers turned on ([{icon, at, text}]).
// A stay is a square numbered by the days that sleep there, a day without one
// ends in a numbered circle. Tapping a day picks it and brings its card into
// view; the days in view are drawn on top and the others fade. The view moves
// to the days picked (or the whole trip) when the pick changes or a button
// asks for it ("trip-map:show", detail {id}), not when the data, the colours
// or the layers change, so a road arriving or an edit keeps the person's
// panning.
import {layerGroup, marker, divIcon, polyline, circleMarker, latLngBounds} from "../vendor/leaflet/leaflet-src.esm.js"
import {osmMap, casing} from "./stop_map_hook"

// Theme tokens (ADR 0014), so both looks keep their contrast; the legend uses the same.
const looks = [
  {line: "stroke-primary", dot: "fill-primary stroke-base-100", end: "bg-primary text-primary-content"},
  {line: "stroke-base-content", dot: "fill-base-content stroke-base-100", end: "bg-base-content text-base-100", dash: "8 8"},
]
// A line's look by road state or by toll, as TripMap's legend draws it
// (line_legend/1): the dash tells them apart without colour.
const unknown = {line: "stroke-base-content/60", dash: "1 9"}
const byState = {
  fine: {line: "stroke-success"},
  attention: {line: "stroke-warning", dash: "10 10"},
  risk: {line: "stroke-error", dash: "14 10 1 10"},
}
const byToll = {true: {line: "stroke-primary"}, false: {line: "stroke-base-content", dash: "10 10"}}
const lineLook = (colour, day, look) => {
  if (colour === "state") return byState[day.state] ?? unknown
  if (colour === "toll") return day.toll === null ? unknown : byToll[day.toll]
  return look
}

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
// A stored place, its layer's icon in a circle; TripMap's legend shows the same (place_class/0).
const place = (icon) => {
  const html = span("flex size-full items-center justify-center rounded-full border-2 border-base-content bg-base-100 text-base-content")
  html.append(span(`${icon} size-4`))
  return divIcon({className: "", html, iconSize: [28, 28]})
}
const end = "flex size-full items-center justify-center text-xs font-bold border-2 border-base-100"
const same = (a, b) => a[0] === b[0] && a[1] === b[1]
const ids = (selected) => new Set(selected.split(",").filter(Boolean).map(Number))

export const TripMap = {
  mounted() {
    this.map = osmMap(this.el)
    this.layers = layerGroup().addTo(this.map)
    // Stored places under the lines and stop dots (overlayPane, 400), so they
    // never hide a stop or take its tap; the days' markers (600) stay on top.
    this.map.createPane("places").style.zIndex = 390
    this.points = new Map()
    // A day's card or "Whole trip" asks to show it here, even when already picked.
    this.el.addEventListener("trip-map:show", ({detail}) => {
      this.el.closest("section").scrollIntoView({block: "start"})
      this.fit(detail?.id ? String(detail.id) : "")
    })
    this.draw()
  },

  updated() {
    this.draw()
  },

  draw() {
    const {map, selected = "", places = "[]", colour = "day"} = this.el.dataset
    const drawn = [map, selected, places, colour]
    if (this.drawn && drawn.every((value, i) => value === this.drawn[i])) return
    // Not again for a pick a button already showed.
    const refit = this.drawn === undefined || this.points.size === 0 || (selected !== this.drawn[1] && selected !== this.fitted)
    this.drawn = drawn
    const picked = ids(selected)
    const days = JSON.parse(map)
    this.layers.clearLayers()
    this.points.clear()

    // Days with something drawn alternate looks, so a day with nothing between
    // two others does not give them the same one.
    const shown = days.filter((d) => d.lines.length > 0 || d.stops.length > 0 || d.end)
    // Where a picked day sleeps stays bright, though the stay's square is the
    // first night's.
    const sleeps = days.filter((d) => picked.has(d.id) && d.end).map((d) => d.end.at)
    // The picked days last, so they are drawn on top.
    const order = [...shown.filter((d) => !picked.has(d.id)), ...shown.filter((d) => picked.has(d.id))]
    const faded = (day) => picked.size > 0 && !picked.has(day.id)
    const weight = (day) => (picked.has(day.id) ? 6 : 4)
    const opacity = (day) => (faded(day) ? 0.3 : 0.85)
    // Every casing first, so none covers another day's line.
    order.forEach((day) => day.lines.forEach((line) => casing(line, weight(day), opacity(day)).addTo(this.layers)))
    order.forEach((day) => {
      const look = looks[shown.indexOf(day) % 2]
      const line = lineLook(colour, day, look)
      const pick = () => {
        this.pushEvent("map_day", {id: day.id})
        // Zoomed here too, as the pick may already be this day.
        this.fit(String(day.id))
        document.getElementById(`day-${day.id}`)?.scrollIntoView({block: "start"})
      }
      const add = (layer, tip) => layer.bindTooltip(span("", tip), {sticky: true}).on("click", pick).addTo(this.layers)
      const points = []

      day.lines.forEach((at) => {
        add(polyline(at, {className: line.line, dashArray: line.dash, weight: weight(day), opacity: opacity(day)}), day.label)
        points.push(...at)
      })
      day.stops.forEach((stop) => {
        const layer = stop.border
          ? marker(stop.at, {icon: border(), keyboard: false, opacity: faded(day) ? 0.4 : 1, zIndexOffset: 500})
          : circleMarker(stop.at, {
              radius: 5,
              weight: 2,
              className: look.dot,
              fillOpacity: faded(day) ? 0.3 : 1,
              opacity: faded(day) ? 0.3 : 1,
            })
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
        const bright = !faded(day) || sleeps.some((s) => same(s, at))
        add(marker(at, {icon, keyboard: false, opacity: bright ? 1 : 0.4, zIndexOffset: picked.has(day.id) ? 1000 : 0}), text)
      }
      if (day.end) points.push(day.end.at)
      if (points.length > 0) this.points.set(day.id, points)
    })

    // Stored places do not move the view. Keyboard users find them in the
    // trip's contacts and stay candidates.
    JSON.parse(places).forEach(({icon, at, text}) =>
      marker(at, {icon: place(icon), keyboard: false, pane: "places"})
        .bindTooltip(span("", text), {sticky: true})
        .addTo(this.layers),
    )

    if (refit) this.fit(selected)
  },

  // The days in view ("12,13"), or the whole trip when none (or they have
  // nothing drawn). Not animated: a button's fit and the pick's redraw come
  // moments apart, and Leaflet drops a zoom asked for mid-animation, leaving
  // lines drawn later clipped to the old view.
  fit(selected) {
    this.fitted = selected
    const picked = [...ids(selected)].flatMap((id) => this.points.get(id) ?? [])
    const view = picked.length > 0 ? picked : [...this.points.values()].flat()
    if (view.length === 0) this.map.setView([0, 0], 1, {animate: false})
    else if (view.length === 1) this.map.setView(view[0], 13, {animate: false})
    else this.map.fitBounds(latLngBounds(view), {padding: [24, 24], maxZoom: 15, animate: false})
  },

  destroyed() {
    this.map.remove()
  },
}
