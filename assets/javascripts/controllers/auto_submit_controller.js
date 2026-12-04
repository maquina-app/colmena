import { Controller } from "@hotwired/stimulus"

// <form data-controller="auto-submit"><select data-action="auto-submit#submit">
// Submits the form as soon as a control changes (a row's role select), through requestSubmit so
// Turbo and the form's validation still run.
export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }
}
