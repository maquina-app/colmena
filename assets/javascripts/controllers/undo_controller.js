import { Controller } from "@hotwired/stimulus"

// The decision bar's undo window: Aprobar (or A) doesn't send at once. The choices give way to a
// "sending in N s" line that counts down, with Deshacer (focused), and the form is sent when the
// delay runs out. Deshacer (or Esc) brings the choices back with nothing sent, and says so.
// Leaving the page mid-window (a Turbo visit, a reload, closing the tab) sends the approval at
// once with a beacon: the person chose to approve, so it is never dropped without a word.
// A send that fails (no redirect) brings the choices back too, so the next Approve waits again.
//
// <div data-controller="undo" data-undo-delay-value="5000"
//      data-undo-one-value="Se envía en %{count} segundo…" data-undo-other-value="Se envía en %{count} segundos…"
//      data-undo-not-sent-value="Nada se envió."
//      data-action="keydown.esc@document->undo#cancel turbo:before-visit@document->undo#flush pagehide@window->undo#flush">
//   <div data-undo-target="choices">
//     <form data-action="submit->undo#hold turbo:submit-end->undo#settle"> …
//   <div data-undo-target="pending" hidden> <span data-undo-target="count"> <button data-undo-target="undo" data-action="undo#cancel">
//   <p data-undo-target="status" role="status">
export default class extends Controller {
  static targets = ["choices", "pending", "undo", "count", "status"]
  static values = { delay: { type: Number, default: 5000 }, one: String, other: String, notSent: String }

  hold(event) {
    if (this.sending) return

    event.preventDefault()
    if (this.timer) return

    this.form = event.target
    this.submitter = event.submitter
    this.say("")
    this.choicesTarget.hidden = true
    this.pendingTarget.hidden = false
    this.undoTarget.disabled = false
    this.undoTarget.focus()
    this.deadline = Date.now() + this.delayValue
    this.tick()
    this.ticker = setInterval(() => this.tick(), 250)
    this.timer = setTimeout(() => this.send(), this.delayValue)
  }

  cancel() {
    if (!this.timer) return

    this.reset()
    this.say(this.notSentValue)
    this.submitter?.focus()
  }

  settle({ detail: { success } }) {
    if (!success) this.reset()
  }

  // Leaving mid-window: send now. A beacon survives the page going away; the server answers the
  // same POST as the form's (its redirect is ignored), and a call decided meanwhile is refused there.
  flush() {
    if (!this.timer || !this.form) return

    // URL-encoded, as the form itself submits: the server refuses a multipart body outside uploads.
    const data = new URLSearchParams(new FormData(this.form, this.submitter))
    this.stop()
    navigator.sendBeacon(this.form.action, data)
  }

  disconnect() {
    if (this.timer) this.flush()
  }

  send() {
    this.stop()
    this.undoTarget.disabled = true
    this.sending = true
    try {
      this.form.requestSubmit(this.submitter)
    } finally {
      this.sending = false
    }
  }

  tick() {
    if (!this.hasCountTarget) return

    const left = Math.max(1, Math.ceil((this.deadline - Date.now()) / 1000))
    if (left === this.left) return

    this.left = left
    this.countTarget.textContent = (left === 1 ? this.oneValue : this.otherValue).replace("%{count}", left)
  }

  say(text) {
    if (this.hasStatusTarget) this.statusTarget.textContent = text
  }

  stop() {
    clearTimeout(this.timer)
    clearInterval(this.ticker)
    this.timer = null
    this.ticker = null
    this.left = null
  }

  reset() {
    this.stop()
    if (!this.hasPendingTarget) return

    this.pendingTarget.hidden = true
    this.choicesTarget.hidden = false
    this.undoTarget.disabled = false
  }
}
