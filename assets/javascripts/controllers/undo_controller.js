import { Controller } from "@hotwired/stimulus"

// The decision bar's undo window: Aprobar (or A) doesn't send at once. The choices give way to a
// "sending in N s" line with Deshacer (focused), and the form is sent when the delay runs out.
// Deshacer (or Esc) brings the choices back with nothing sent; leaving the page sends nothing.
// A send that fails (no redirect) brings the choices back too, so the next Approve waits again.
//
// <div data-controller="undo" data-undo-delay-value="5000"
//      data-action="keydown.esc@document->undo#cancel">
//   <div data-undo-target="choices">
//     <form data-action="submit->undo#hold turbo:submit-end->undo#settle"> …
//   <div data-undo-target="pending" hidden> <button data-undo-target="undo" data-action="undo#cancel">
export default class extends Controller {
  static targets = ["choices", "pending", "undo"]
  static values = { delay: { type: Number, default: 5000 } }

  hold(event) {
    if (this.sending) return

    event.preventDefault()
    if (this.timer) return

    const form = event.target
    this.submitter = event.submitter
    this.choicesTarget.hidden = true
    this.pendingTarget.hidden = false
    this.undoTarget.disabled = false
    this.undoTarget.focus()
    this.timer = setTimeout(() => this.send(form), this.delayValue)
  }

  cancel() {
    if (!this.timer) return

    this.reset()
    this.submitter?.focus()
  }

  settle({ detail: { success } }) {
    if (!success) this.reset()
  }

  disconnect() {
    if (this.timer) this.reset()
  }

  teardown() {
    this.reset()
  }

  send(form) {
    this.timer = null
    this.undoTarget.disabled = true
    this.sending = true
    try {
      form.requestSubmit(this.submitter)
    } finally {
      this.sending = false
    }
  }

  reset() {
    clearTimeout(this.timer)
    this.timer = null
    if (!this.hasPendingTarget) return

    this.pendingTarget.hidden = true
    this.choicesTarget.hidden = false
    this.undoTarget.disabled = false
  }
}
