import { Controller } from "@hotwired/stimulus"

// The Add provider form's Base URL placeholder follows the chosen provider (Ollama's is
// http://localhost:11434/v1, not OpenAI's), so the example never points at the wrong service.
//
// <form data-controller="provider-form" data-action="change->provider-form#sync turbo:render@document->provider-form#sync"
//       data-provider-form-urls-value='{"openai":"https://api.openai.com/v1", …}'>
//   <select name="provider"> <input name="base_url">
export default class extends Controller {
  static values = { urls: Object }

  connect() {
    this.sync()
  }

  sync() {
    const url = this.urlsValue[this.element.elements.namedItem("provider").value]
    this.element.elements.namedItem("base_url").placeholder = url || "https://…"
  }
}
