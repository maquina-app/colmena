import { Controller } from "@hotwired/stimulus"

// <form data-controller="dropzone"> around a <label data-dropzone-target="zone"> holding the file
// input: highlights the zone while a file is dragged over it, puts a dropped file in the input and
// submits the form through requestSubmit (so `required` and Turbo still apply). The plain submit
// button (fallback) is for pages without JavaScript; CSS hides it when scripting is enabled.
export default class extends Controller {
  static targets = ["zone", "input"]

  disconnect() {
    this.leave()
  }

  // Before Turbo caches the page: no drag highlight in the snapshot.
  teardown() {
    this.leave()
  }

  over(event) {
    event.preventDefault()
    this.zoneTarget.dataset.over = "true"
  }

  // dragleave also fires when the pointer crosses into the zone's own children: ignore those.
  leave(event) {
    if (event?.relatedTarget && this.zoneTarget.contains(event.relatedTarget)) return
    if (this.hasZoneTarget) delete this.zoneTarget.dataset.over
  }

  drop(event) {
    event.preventDefault()
    this.leave()
    const files = event.dataTransfer?.files
    if (!files || files.length !== 1) return

    this.inputTarget.files = files
    this.submit()
  }

  submit() {
    if (this.inputTarget.files.length > 0) this.element.requestSubmit()
  }
}
