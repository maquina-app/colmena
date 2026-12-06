import { Controller } from "@hotwired/stimulus"

// The decision bar's decline step, without a request: Rechazar swaps the choices for a reason
// field (focused) with its own Rechazar and Volver; Volver (or Esc) swaps back and focuses the
// first Rechazar. teardown() restores the choices before Turbo caches the page.
export default class extends Controller {
  static targets = ["choices", "reason", "input", "trigger"]

  start() {
    this.choicesTarget.hidden = true
    this.reasonTarget.hidden = false
    this.inputTarget.focus()
  }

  back() {
    this.show()
    this.triggerTarget.focus()
  }

  teardown() {
    if (this.hasChoicesTarget && this.hasReasonTarget) this.show()
  }

  show() {
    this.reasonTarget.hidden = true
    this.choicesTarget.hidden = false
  }
}
