import { Controller } from "@hotwired/stimulus"

// A person's role select doesn't save on change: on Windows, arrow keys on a closed select fire
// change, so browsing the options would demote someone. Guardar appears once the choice differs
// from the saved role and saves it; Esc puts the saved role back. A 422 morph (the invite dialog)
// keeps this connected but drops the hidden attribute, so it resyncs on turbo:morph. Without JavaScript, Guardar
// always shows.
//
// <form data-controller="role-change" data-role-change-saved-value="operator">
//   <select data-role-change-target="select" data-action="role-change#sync keydown.esc->role-change#reset">
//   <button data-role-change-target="save" type="submit">
export default class extends Controller {
  static targets = ["select", "save"]
  static values = { saved: String }

  connect() {
    this.sync()
  }

  sync() {
    this.saveTarget.hidden = this.selectTarget.value === this.savedValue
  }

  reset() {
    this.selectTarget.value = this.savedValue
    this.sync()
  }
}
