// Map beside a stop form (AD-03), on OpenStreetMap tiles. Tapping the map or
// dragging the marker writes "lat, lon" into the form's coordinates field;
// a search result does the same through the "stop-map:pick" event
// ({lat, lon} in its detail). Typing in the field moves the marker. The field
// stays the source of truth: the server parses and validates it on save.
// Under the marker, the route of the leg (or the day) the form is in
// (data-route: {stops, lines}, see drawRoute).
// Leaflet comes from deps/leaflet (mix.exs). Its source has no licence banner
// (Leaflet's own build adds one), so the bundle keeps this copy:
/*! Leaflet 1.9.4, a JS library for interactive maps. https://leafletjs.com
 * (c) 2010-2023 Vladimir Agafonkin, (c) 2010-2011 CloudMade
 * BSD-2-Clause: https://github.com/Leaflet/Leaflet/blob/v1.9.4/LICENSE */
import {map, tileLayer, marker, divIcon, latLng, latLngBounds, polyline, circleMarker} from "leaflet/src/Leaflet.js"

const parse = (text) => {
  const parts = text.trim().split(/\s*[,;]\s*|\s+/).filter(Boolean)
  if (parts.length !== 2) return null
  const [lat, lon] = parts.map(Number)
  if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) return null
  return latLng(lat, lon)
}

// A map on OpenStreetMap tiles; the dashboard's and the trip's maps use it too.
// OSM tile policy: attribution shown, light use (a map or two on a page).
// With "reduce motion" it neither animates zoom nor fades tiles in, and a
// dragged map stops where it is let go; a hook moving the view passes
// {animate: !still()} for the pan.
export const still = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches
export const osmMap = (el) => {
  const motion = !still()
  const osm = map(el, {worldCopyJump: true, zoomAnimation: motion, fadeAnimation: motion, inertia: motion})
  tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
    maxZoom: 19,
    attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>',
  }).addTo(osm)
  return osm
}

// A route on a map, the dashboard's too: one line per leg ([[lat, lon], ...],
// along the road once the server knows it, else straight between the stops)
// and a dot per stop ([lat, lon]). Returns every point drawn, to fit the view.
// Theme tokens (ADR 0014), each line over a casing, so it reads on day and night tiles.
export const drawRoute = (layer, {stops, lines}) => {
  const drawn = lines.filter((line) => line.length > 1)
  drawn.forEach((line) => casing(line, 4).addTo(layer))
  drawn.forEach((line) => polyline(line, {className: "stroke-primary", weight: 4}).addTo(layer))
  stops.forEach((point) =>
    circleMarker(point, {radius: 5, weight: 2, className: "fill-primary stroke-base-100", fillOpacity: 1}).addTo(layer),
  )
  return [...stops, ...lines.flat()]
}

// Under a line `weight` px wide, a wider one in the page's colour; not a tap target.
export const casing = (line, weight, opacity = 1) =>
  polyline(line, {className: "stroke-base-100", weight: weight + 4, opacity, interactive: false})

// A 22 px dot on a 44 px target, so a finger can drag it.
export const pin = divIcon({
  className: "",
  html: '<span class="block size-[22px] m-[11px] rounded-full bg-primary border-2 border-white shadow-md"></span>',
  iconSize: [44, 44],
})

export const StopMap = {
  mounted() {
    const form = document.getElementById(this.el.dataset.form)
    const input = form.elements.namedItem(this.el.dataset.field)

    this.map = osmMap(this.el)
    const around = drawRoute(this.map, JSON.parse(this.el.dataset.route))

    let pinned = null
    const show = (point) => {
      if (pinned) return pinned.setLatLng(point)
      pinned = marker(point, {icon: pin, draggable: true}).addTo(this.map)
      pinned.on("dragend", () => write(pinned.getLatLng().wrap()))
    }
    const write = (point) => {
      input.value = `${point.lat.toFixed(5)}, ${point.lng.toFixed(5)}`
    }

    this.map.on("click", ({latlng}) => {
      const point = latlng.wrap()
      show(point)
      write(point)
    })

    this.el.addEventListener("stop-map:pick", ({detail}) => {
      const point = latLng(detail.lat, detail.lon)
      show(point)
      write(point)
      this.map.setView(point, 15, {animate: !still()})
    })

    input.addEventListener("input", () => {
      const point = parse(input.value)
      if (point) {
        show(point)
        this.map.setView(point, Math.max(this.map.getZoom(), 13), {animate: !still()})
      }
    })

    const start = parse(input.value)
    if (start) {
      show(start)
      this.map.setView(start, 13)
    } else if (around.length > 0) {
      this.map.fitBounds(latLngBounds(around), {padding: [24, 24], maxZoom: 15})
    } else {
      this.map.setView([0, 0], 1)
    }
  },

  destroyed() {
    this.map.remove()
  },
}
