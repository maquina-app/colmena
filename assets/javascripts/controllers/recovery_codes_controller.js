import { Controller } from "@hotwired/stimulus"

// The recovery codes page: "Ya los guardé" waits until the codes were copied or downloaded, since
// they are never shown again. Without JavaScript nothing waits.
// <div data-controller="recovery-codes">
//   <button data-action="recovery-codes#saved">Copiar todos</button>  <a download data-action="recovery-codes#saved">
//   <span data-recovery-codes-target="done" data-action="click->recovery-codes#guard"><a …>Ya los guardé</a></span>
//   <p data-recovery-codes-target="hint" hidden>Cópialos o descárgalos para seguir.</p>
// </div>
export default class extends Controller {
  static targets = ["done", "hint"]

  connect() {
    if (this.isSaved) return

    this.done.setAttribute("aria-disabled", "true")
    this.done.setAttribute("aria-describedby", this.hintTarget.id)
    this.hintTarget.hidden = false
  }

  // A click on Copiar or Descargar counts, even when the clipboard refused and the codes were
  // selected for Ctrl+C instead.
  saved() {
    this.isSaved = true
    this.done.removeAttribute("aria-disabled")
    this.done.removeAttribute("aria-describedby")
    this.hintTarget.hidden = true
  }

  guard(event) {
    if (this.done.getAttribute("aria-disabled") === "true") event.preventDefault()
  }

  // The link the button partial renders inside the target.
  get done() {
    return this.doneTarget.querySelector("a")
  }
}
