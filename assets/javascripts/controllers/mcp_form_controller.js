import { Controller } from "@hotwired/stimulus"

// The Add MCP server form shows only the fields its choices use: URL for http and sse, Command
// for stdio, Token for token access; a stdio server has no access to choose (it is always none).
// A field it hides is disabled too, so nothing typed there before a change of mind is sent.
// Without JavaScript every field shows, and the server's validations say which to leave empty.
// A 422 morphs the form in place without reconnecting this controller, so it syncs after a morph too.
//
// <form data-controller="mcp-form" data-action="change->mcp-form#sync turbo:morph@document->mcp-form#sync">
//   <select name="transport"> <input name="url"> <input name="command"> <select name="auth_kind"> <input name="token">
export default class extends Controller {
  connect() {
    this.sync()
  }

  sync() {
    const stdio = this.field("transport").value === "stdio"
    if (stdio) this.field("auth_kind").value = "none"
    this.toggle("url", !stdio)
    this.toggle("command", stdio)
    this.toggle("auth_kind", !stdio, { keepEnabled: true })
    this.toggle("token", !stdio && this.field("auth_kind").value === "bearer")
  }

  toggle(name, shown, { keepEnabled = false } = {}) {
    const input = this.field(name)
    input.closest('[data-component="field"]').hidden = !shown
    if (!keepEnabled) input.disabled = !shown
  }

  field(name) {
    return this.element.elements.namedItem(name)
  }
}
