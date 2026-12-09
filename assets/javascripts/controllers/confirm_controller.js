import { Controller } from "@hotwired/stimulus"

// One confirmation dialog for many forms (the Memory tab's per-key Borrar): a form's submit opens
// the dialog naming its item, and the dialog's confirm button sends that form. Without
// JavaScript the form sends at once, as the server needs nothing more.
//
// <div data-controller="confirm">
//   <form data-action="submit->confirm#ask" data-confirm-name-param="customer.42"> …
//   <dialog> … <span data-confirm-target="name"></span> … <button type="button" data-action="confirm#send">
export default class extends Controller {
  static targets = ["name"]

  ask(event) {
    if (this.sending) return

    event.preventDefault()
    this.form = event.target
    this.nameTargets.forEach((target) => { target.textContent = event.params.name })
    this.dialog.showModal()
  }

  send() {
    if (!this.form) return

    this.dialog.close()
    this.sending = true
    this.form.requestSubmit()
    this.sending = false
    this.form = null
  }

  disconnect() {
    this.form = null
  }

  get dialog() {
    return this.element.querySelector("dialog")
  }
}
