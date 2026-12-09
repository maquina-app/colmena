import { Controller } from "@hotwired/stimulus"

// A new account's time zone starts at the browser's own, when the list has it: the server can only
// guess (DEFAULT_TIME_ZONE). Never after a 422, which keeps what the person chose.
//
// <select data-controller="time-zone" data-time-zone-guess-value="true">
export default class extends Controller {
  static values = { guess: Boolean }

  connect() {
    if (!this.guessValue) return

    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone
    if ([...this.element.options].some((option) => option.value === zone)) this.element.value = zone
  }
}
