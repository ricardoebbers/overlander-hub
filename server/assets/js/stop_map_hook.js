// Map beside a stop form (AD-03), on OpenStreetMap tiles. Tapping the map or
// dragging the marker writes "lat, lon" into the form's coordinates field;
// a search result does the same through the "stop-map:pick" event
// ({lat, lon, name} in its detail). Typing in the field moves the marker. The
// field stays the source of truth: the server parses and validates it on save.
// Under the marker, the route of the leg (or the day) the form is in
// (data-route: {stops, lines}, see drawRoute), drawn again when it changes:
// a stop added with the form left open, a road found meanwhile.
// With data-name-field, the form's name field takes the place's name: a search
// result's, or for a point tapped, dragged to or typed, the one the server
// finds there (the component's "name_at", answered by "stop-map:name"). Only
// while that field is empty or holds a name filled in this way: a name the
// owner typed is never replaced. Fields written here send a "change" event,
// so the form's phx-change keeps them through a re-render.
// Leaflet comes from deps/leaflet (mix.exs). Its source has no licence banner
// (Leaflet's own build adds one), so the bundle keeps this copy:
/*! Leaflet 1.9.4, a JS library for interactive maps. https://leafletjs.com
 * (c) 2010-2023 Vladimir Agafonkin, (c) 2010-2011 CloudMade
 * BSD-2-Clause: https://github.com/Leaflet/Leaflet/blob/v1.9.4/LICENSE */
import {map, tileLayer, marker, divIcon, latLng, latLngBounds, polyline, circleMarker, layerGroup} from "leaflet/src/Leaflet.js"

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

const text = (point) => `${point.lat.toFixed(5)}, ${point.lng.toFixed(5)}`

// "change", not "input": typing in the field moves the marker on "input".
const changed = (field) => field.dispatchEvent(new Event("change", {bubbles: true}))

export const StopMap = {
  mounted() {
    const form = document.getElementById(this.el.dataset.form)
    const input = form.elements.namedItem(this.el.dataset.field)
    const nameField = this.el.dataset.nameField && form.elements.namedItem(this.el.dataset.nameField)
    // The name last filled in here: the next place may replace it.
    let filled = ""

    this.input = input
    this.map = osmMap(this.el)
    this.route = layerGroup().addTo(this.map)
    this.drawn = this.el.dataset.route
    const around = drawRoute(this.route, JSON.parse(this.drawn))

    this.pinned = null
    const show = (point) => {
      if (this.pinned) return this.pinned.setLatLng(point)
      this.pinned = marker(point, {icon: pin, draggable: true}).addTo(this.map)
      this.pinned.on("dragend", () => place(this.pinned.getLatLng().wrap()))
    }
    const write = (point) => {
      input.value = text(point)
      changed(input)
    }
    const wantsName = () => nameField && (nameField.value.trim() === "" || nameField.value === filled)
    const fillName = (name) => {
      if (!name || !wantsName()) return
      nameField.value = filled = name
      changed(nameField)
    }
    const askName = (point) => {
      if (wantsName()) this.pushEventTo(this.el, "name_at", {lat: Number(point.lat.toFixed(5)), lon: Number(point.lng.toFixed(5))})
    }
    // A point with no name of its own: the server looks one up.
    const place = (point) => {
      write(point)
      askName(point)
    }

    this.map.on("click", ({latlng}) => {
      const point = latlng.wrap()
      show(point)
      place(point)
    })

    this.el.addEventListener("stop-map:pick", ({detail}) => {
      const point = latLng(detail.lat, detail.lon)
      show(point)
      write(point)
      fillName(detail.name)
      this.map.setView(point, 15, {animate: !still()})
    })

    // The server's name for a point, if the field still holds that point.
    this.handleEvent("stop-map:name", ({id, lat, lon, name}) => {
      const point = parse(input.value)
      if (id === this.el.id && point && text(point) === text(latLng(lat, lon))) fillName(name)
    })

    input.addEventListener("input", () => {
      const point = parse(input.value)
      if (point) {
        show(point)
        this.map.setView(point, Math.max(this.map.getZoom(), 13), {animate: !still()})
      }
    })

    // Typed coordinates, once the owner leaves the field.
    input.addEventListener("change", (event) => {
      const point = event.isTrusted && parse(input.value)
      if (point) askName(point)
    })

    const start = parse(input.value)
    if (start) {
      show(start)
      this.map.setView(start, 13)
    } else {
      this.fit(around)
    }
  },

  // The route changed (a stop added, a road found). A form emptied for the
  // next stop loses its marker and shows the whole route again.
  updated() {
    if (this.el.dataset.route === this.drawn) return
    this.drawn = this.el.dataset.route
    this.route.clearLayers()
    const around = drawRoute(this.route, JSON.parse(this.drawn))
    if (this.pinned && !parse(this.input.value)) {
      this.pinned.remove()
      this.pinned = null
      this.fit(around)
    }
  },

  fit(around) {
    if (around.length > 0) this.map.fitBounds(latLngBounds(around), {padding: [24, 24], maxZoom: 15})
    else this.map.setView([0, 0], 1)
  },

  destroyed() {
    this.map.remove()
  },
}
