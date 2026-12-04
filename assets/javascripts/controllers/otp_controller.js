import { Controller } from "@hotwired/stimulus"

// <div data-controller="otp">
//   <input type="hidden" name="code" data-otp-target="code">
//   <input data-otp-target="digit" data-action="input->otp#input keydown->otp#keydown paste->otp#paste"> ×6
// </div>
// One digit per box: typing moves to the next box, Backspace on an empty box goes back, and a paste
// or an autofilled code spreads across the boxes. The hidden `code` input always holds the digits;
// the form is submitted once all six are there. teardown() empties the boxes before Turbo caches.
export default class extends Controller {
  static targets = ["digit", "code"]

  input(event) {
    const box = event.target
    let digits = box.value.replace(/\D/g, "")
    // Typing over a filled box replaces its digit; only autofill brings several at once.
    if (event.inputType === "insertText") digits = digits.slice(-1)
    if (digits.length > 1) return this.spread(digits, this.digitTargets.indexOf(box))

    box.value = digits
    this.sync()
    if (digits) this.focusAfter(box)
  }

  keydown(event) {
    const index = this.digitTargets.indexOf(event.target)
    if (event.key === "Backspace" && !event.target.value && index > 0) {
      event.preventDefault()
      const previous = this.digitTargets[index - 1]
      previous.value = ""
      previous.focus()
      this.sync()
    } else if (event.key === "ArrowLeft" && index > 0) {
      this.digitTargets[index - 1].focus()
    } else if (event.key === "ArrowRight" && index < this.digitTargets.length - 1) {
      this.digitTargets[index + 1].focus()
    }
  }

  paste(event) {
    const digits = (event.clipboardData?.getData("text") ?? "").replace(/\D/g, "")
    if (!digits) return

    event.preventDefault()
    this.spread(digits, this.digitTargets.indexOf(event.target))
  }

  teardown() {
    this.digitTargets.forEach((box) => { box.value = "" })
    this.codeTarget.value = ""
  }

  // A full code (autofill, or a paste into the first box) starts over at the first box.
  spread(digits, from) {
    const start = digits.length >= this.digitTargets.length ? 0 : Math.max(from, 0)
    const boxes = this.digitTargets.slice(start)
    boxes.forEach((box, offset) => { if (offset < digits.length) box.value = digits[offset] })
    this.sync()
    const last = boxes[Math.min(digits.length, boxes.length) - 1]
    if (last) this.focusAfter(last)
  }

  focusAfter(box) {
    const next = this.digitTargets[this.digitTargets.indexOf(box) + 1]
    if (next) return next.focus()

    if (this.complete) this.element.closest("form")?.requestSubmit()
  }

  sync() {
    this.codeTarget.value = this.digitTargets.map((box) => box.value).join("")
  }

  get complete() {
    return this.digitTargets.every((box) => /^\d$/.test(box.value))
  }
}
