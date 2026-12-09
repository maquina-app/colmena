import { Controller } from "@hotwired/stimulus"

// The prices dialog's Editar: fills the form with a saved price, which Guardar precio replaces
// (one price per model), and focuses its first price. No retyping the model's name.
//
// <div data-controller="price-form">
//   <button type="button" data-action="price-form#fill"
//           data-price-form-price-param='{"model":"gpt-5","input":"1.25","output":"10"}'>
// One JSON object: Stimulus parses each param as JSON, so a lone model param "1e3" would turn into
// 1000 and "null" into nothing; strings inside an object stay strings.
//   <form data-price-form-target="form"> <input name="model"> <input name="input"> …
export default class extends Controller {
  static targets = ["form"]

  fill({ params: { price } }) {
    const field = (name) => this.formTarget.elements.namedItem(name)
    for (const name of ["model", "input", "output", "cache_read"]) field(name).value = price[name] ?? ""
    field("input").focus()
  }
}
