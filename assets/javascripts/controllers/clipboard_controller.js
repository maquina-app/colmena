import { Controller } from "@hotwired/stimulus"

// <div data-controller="clipboard" data-clipboard-copied-label-value="Copiado">
//   <input data-clipboard-target="source" readonly value="col_pat_…">  (or any element: its text)
//   <button data-action="clipboard#copy">Copiar</button>
// </div>
// Copies the source's value (inputs, textareas) or its text, or the text value when the shown
// form differs from the copied one (a key shown in groups of 4). With copiedLabel, the clicked
// button's label reads it for 2 s; teardown() puts the label back before Turbo caches the page.
export default class extends Controller {
  static targets = ["source"]
  static values = { copiedLabel: String, text: String }

  disconnect() {
    this.restore()
  }

  async copy(event) {
    const text = this.hasTextValue ? this.textValue : this.isField ? this.sourceTarget.value : this.sourceTarget.innerText.trim()
    try {
      await navigator.clipboard.writeText(text)
    } catch {
      return this.select()
    }
    this.confirm(event.currentTarget)
  }

  teardown() {
    this.restore()
  }

  // No clipboard access (an insecure origin, a denied permission): select it for Ctrl+C instead.
  select() {
    if (this.isField) return this.sourceTarget.select()

    window.getSelection()?.selectAllChildren(this.sourceTarget)
  }

  // Swaps the button's last text node, so an icon inside it stays.
  confirm(button) {
    if (!this.hasCopiedLabelValue) return

    this.restore()
    const label = [...button.childNodes].reverse().find((node) => node.nodeType === Node.TEXT_NODE && node.nodeValue.trim())
    if (!label) return

    this.copied = { label, text: label.nodeValue }
    label.nodeValue = this.copiedLabelValue
    this.timeout = setTimeout(() => this.restore(), 2000)
  }

  restore() {
    clearTimeout(this.timeout)
    if (!this.copied) return

    this.copied.label.nodeValue = this.copied.text
    this.copied = null
  }

  get isField() {
    return this.sourceTarget instanceof HTMLInputElement || this.sourceTarget instanceof HTMLTextAreaElement
  }
}
