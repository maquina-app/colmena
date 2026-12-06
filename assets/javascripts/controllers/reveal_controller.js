import { Controller } from "@hotwired/stimulus"

// Team → Avisos: a saved webhook shows only its hint; "Reemplazar" reveals an empty URL field
// (focused). teardown() hides and empties it again before Turbo caches the page.
export default class extends Controller {
  static targets = ["saved", "field", "input"]

  show() {
    this.savedTarget.hidden = true
    this.fieldTarget.hidden = false
    this.inputTarget.focus()
  }

  teardown() {
    this.savedTarget.hidden = false
    this.fieldTarget.hidden = true
    this.inputTarget.value = ""
  }
}
