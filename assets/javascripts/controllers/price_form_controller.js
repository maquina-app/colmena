import { Controller } from "@hotwired/stimulus"

// The prices dialog's Editar: fills the form with a saved price, which Guardar precio replaces
// (one price per model), and focuses its first price. No retyping the model's name.
//
// <div data-controller="price-form">
//   <button type="button" data-action="price-form#fill" data-price-form-model-param="gpt-5"
//           data-price-form-input-param="1.25" data-price-form-output-param="10" data-price-form-cache-read-param="">
//   <form data-price-form-target="form"> <input name="model"> <input name="input"> …
export default class extends Controller {
  static targets = ["form"]

  fill({ params: { model, input, output, cacheRead } }) {
    const field = (name) => this.formTarget.elements.namedItem(name)
    field("model").value = model
    field("input").value = input ?? ""
    field("output").value = output ?? ""
    field("cache_read").value = cacheRead ?? ""
    field("input").focus()
  }
}
