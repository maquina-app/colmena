import { Controller } from "@hotwired/stimulus"

// The recovery codes page. "Ya los guardé" waits until the codes were copied or downloaded, since
// they are never shown again, and Descargar builds the file in memory when clicked: a data: URL
// would leave the codes in the browser's download history. Without JavaScript, Descargar stays
// hidden and nothing waits.
// <div data-controller="recovery-codes" data-recovery-codes-file-value="…" data-recovery-codes-name-value="codes.txt">
//   <button data-action="recovery-codes#saved">Copiar todos</button>
//   <span data-recovery-codes-target="download" hidden><a href="#" data-action="recovery-codes#download">Descargar</a></span>
//   <span data-recovery-codes-target="done" data-action="click->recovery-codes#guard"><a …>Ya los guardé</a></span>
//   <p data-recovery-codes-target="hint" id="…" hidden>Cópialos o descárgalos para seguir.</p>
// </div>
export default class extends Controller {
  static targets = ["done", "hint", "download"]
  static values = { saved: Boolean, file: String, name: String }

  connect() {
    this.downloadTarget.hidden = false
    this.savedValueChanged()
  }

  // A click on Copiar counts, even when the clipboard refused and the codes were selected for
  // Ctrl+C instead.
  saved() {
    this.savedValue = true
  }

  download(event) {
    const link = event.currentTarget
    const url = URL.createObjectURL(new Blob([this.fileValue], { type: "text/plain" }))
    link.href = url
    link.download = this.nameValue
    // Firefox starts the download after this handler returns: release the file a moment later.
    setTimeout(() => { URL.revokeObjectURL(url); link.href = "#" }, 1000)
    this.saved()
  }

  guard(event) {
    if (!this.savedValue) event.preventDefault()
  }

  savedValueChanged() {
    const link = this.doneLink
    if (!link) return

    if (this.savedValue) {
      link.removeAttribute("aria-disabled")
      link.removeAttribute("aria-describedby")
    } else {
      link.setAttribute("aria-disabled", "true")
      link.setAttribute("aria-describedby", this.hintTarget.id)
    }
    this.hintTarget.hidden = this.savedValue
  }

  // The <a> the button partial renders inside the target.
  get doneLink() {
    return this.hasDoneTarget ? this.doneTarget.querySelector("a") : null
  }
}
