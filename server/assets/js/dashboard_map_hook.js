// The dashboard's map: the day's route and the last known position
// (data-map: {position: {lat, lon} | null, stops, lines}; see drawRoute). The
// view only moves when the data changes, so a person's panning survives the
// periodic reloads.
import {layerGroup, marker, latLngBounds} from "../vendor/leaflet/leaflet-src.esm.js"
import {osmMap, pin, drawRoute, still} from "./stop_map_hook"

export const DashboardMap = {
  mounted() {
    this.map = osmMap(this.el)
    this.layers = layerGroup().addTo(this.map)
    this.draw()
  },

  updated() {
    this.draw()
  },

  draw() {
    if (this.el.dataset.map === this.drawn) return
    this.drawn = this.el.dataset.map
    const {position, stops, lines} = JSON.parse(this.drawn)
    this.layers.clearLayers()

    const points = drawRoute(this.layers, {stops, lines})
    if (position) {
      const here = [position.lat, position.lon]
      points.push(here)
      marker(here, {icon: pin}).addTo(this.layers)
    }

    const animate = !still()
    if (points.length === 0) this.map.setView([0, 0], 1, {animate})
    else if (points.length === 1) this.map.setView(points[0], 13, {animate})
    else this.map.fitBounds(latLngBounds(points), {padding: [24, 24], maxZoom: 15, animate})
  },

  destroyed() {
    this.map.remove()
  },
}
