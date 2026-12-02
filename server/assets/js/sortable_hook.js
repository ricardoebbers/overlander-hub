// Drag-and-drop reordering for one list. Children carrying data-sortable-item
// are the movable items; dropping one onto another sends
// "move" {type, id, position} to the LiveView, which renumbers on the server.
// Nested lists each run their own hook; events stop at the list that owns them.

export const Sortable = {
  mounted() {
    let dragged = null

    // The item of *this* list that contains `node`, ignoring nested lists' items.
    const ownItem = (node) => {
      let current = node instanceof Element ? node : node?.parentElement
      while (current && current !== this.el) {
        if (current.parentElement === this.el && current.matches("[data-sortable-item]")) return current
        current = current.parentElement
      }
      return null
    }

    this.el.addEventListener("dragstart", (event) => {
      const item = ownItem(event.target)
      if (!item || event.target !== item) return
      dragged = item
      event.stopPropagation()
      event.dataTransfer.effectAllowed = "move"
      event.dataTransfer.setData("text/plain", item.dataset.id)
    })

    this.el.addEventListener("dragover", (event) => {
      if (dragged && ownItem(event.target)) {
        event.preventDefault()
        event.stopPropagation()
      }
    })

    this.el.addEventListener("drop", (event) => {
      const target = ownItem(event.target)
      if (!dragged || !target) return
      event.preventDefault()
      event.stopPropagation()
      const items = [...this.el.children].filter((child) => child.matches("[data-sortable-item]"))
      const position = items.indexOf(target) + 1
      if (target !== dragged) this.pushEvent("move", {type: this.el.dataset.type, id: dragged.dataset.id, position})
      dragged = null
    })

    this.el.addEventListener("dragend", () => {
      dragged = null
    })
  },
}
