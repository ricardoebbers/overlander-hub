// The dashboard's map: the day's route and the last known position, as the
// server already filtered them for this person (data-map: {precision,
// position: {lat, lon} | null, route: [[lat, lon], ...]}). A city-level
// position is drawn as an area, not a pin. The view only moves when the data
// changes, so a person's panning survives the periodic reloads.
import {layerGroup, polyline, circleMarker, circle, marker, latLngBounds} from "../vendor/leaflet/leaflet-src.esm.js"
import {osmMap, pin} from "./stop_map_hook"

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
    const {precision, position, route} = JSON.parse(this.drawn)
    this.layers.clearLayers()

    if (route.length > 1) polyline(route, {weight: 4, opacity: 0.7}).addTo(this.layers)
    route.forEach((point) => circleMarker(point, {radius: 5}).addTo(this.layers))

    const points = [...route]
    if (position) {
      const here = [position.lat, position.lon]
      points.push(here)
      if (precision === "city") circle(here, {radius: 5500}).addTo(this.layers)
      else marker(here, {icon: pin}).addTo(this.layers)
    }

    if (points.length === 0) this.map.setView([0, 0], 1)
    else if (points.length === 1) this.map.setView(points[0], precision === "city" ? 10 : 13)
    else this.map.fitBounds(latLngBounds(points), {padding: [24, 24], maxZoom: precision === "city" ? 10 : 15})
  },

  destroyed() {
    this.map.remove()
  },
}
