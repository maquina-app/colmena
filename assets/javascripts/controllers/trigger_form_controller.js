import { Controller } from "@hotwired/stimulus"

// New trigger: the "Se activa" switch shows the schedule or the webhook section without a request,
// and disables the hidden one (a disabled fieldset submits nothing). The verifier select shows the
// pasted-secret field only for senders that issue their own secret. teardown() puts back the
// server-rendered state before Turbo caches the page.
export default class extends Controller {
  static targets = ["kind", "choice", "verifier", "pasted", "generated"]
  static values = { pasted: Array }

  connect() {
    this.serverKind = this.kindTarget.value
    this.serverVerifier = this.hasVerifierTarget ? this.verifierTarget.value : null
  }

  choose(event) {
    this.show(event.currentTarget.value)
  }

  verify() {
    if (!this.hasPastedTarget) return

    const pasted = this.pastedValue.includes(this.verifierTarget.value)
    this.pastedTarget.hidden = !pasted
    this.pastedTarget.querySelectorAll("input").forEach((input) => { input.disabled = !pasted })
    if (this.hasGeneratedTarget) this.generatedTarget.hidden = pasted
  }

  teardown() {
    this.show(this.serverKind)
    if (this.hasVerifierTarget) {
      this.verifierTarget.value = this.serverVerifier
      this.verify()
    }
  }

  show(kind) {
    this.kindTarget.value = kind
    this.choiceTargets.forEach((choice) => choice.setAttribute("aria-pressed", String(choice.value === kind)))
    this.element.querySelectorAll("[data-kind]").forEach((section) => {
      const hidden = section.dataset.kind !== kind
      section.hidden = hidden
      section.disabled = hidden
    })
  }
}
