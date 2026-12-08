import { Controller } from "@hotwired/stimulus"

// The Inbox desk's keyboard: J/K move between waiting items (not while an approval waits to be
// sent), A approves, D starts a decline, and Ctrl/Cmd+Enter sends an answer. Keys are ignored
// while typing in a field or with a modifier.
//
// <div data-controller="inbox" data-action="keydown@document->inbox#keydown"> …
//   <a data-inbox-target="item" aria-current="true"> …
//   <button data-inbox-target="approve"> <button data-inbox-target="decline">
//   <textarea data-action="keydown->inbox#submitAnswer">
export default class extends Controller {
  static targets = ["item", "approve", "decline"]

  keydown(event) {
    if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey || this.typing(event.target)) return

    switch (event.key.toLowerCase()) {
      case "j": return this.waiting() || this.move(event, 1)
      case "k": return this.waiting() || this.move(event, -1)
      case "a": return this.press(event, this.hasApproveTarget && this.approveTarget)
      case "d": return this.press(event, this.hasDeclineTarget && this.declineTarget)
    }
  }

  // Ctrl/Cmd+Enter in the answer submits its form.
  submitAnswer(event) {
    if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return

    event.preventDefault()
    event.target.form?.requestSubmit()
  }

  move(event, step) {
    const items = this.itemTargets
    if (items.length === 0) return

    const current = items.findIndex((item) => item.getAttribute("aria-current") === "true")
    const next = items[Math.min(Math.max(current + step, 0), items.length - 1)]
    if (!next || next === items[current]) return

    event.preventDefault()
    next.click()
  }

  press(event, button) {
    if (!button || button.closest("[hidden]")) return

    event.preventDefault()
    button.click()
  }

  // An approval in its undo window (undo controller): J/K would leave it unsent without a word.
  waiting() {
    return this.element.querySelector("[data-undo-target='pending']:not([hidden])") !== null
  }

  typing(element) {
    return element instanceof HTMLElement && (element.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(element.tagName))
  }
}
