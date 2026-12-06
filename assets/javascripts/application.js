// Every module comes from config/importmap.rb. No Node, no bundler.
import "@hotwired/turbo"
import { Application } from "stimulus"
import { eagerLoadControllersFrom } from "stimulus-loading"

const application = Application.start()

// Registers every assets/javascripts/controllers/**/*_controller.js pinned in the import map:
// foo_bar_controller.js → "foo-bar", admin/user_controller.js → "admin--user".
eagerLoadControllersFrom("controllers", application)

// Turbo snapshots the page before leaving it: let controllers put back server-rendered state
// (e.g. relative-time's absolute text) so a cached preview isn't stale.
document.addEventListener("turbo:before-cache", () => {
  application.controllers.forEach((controller) => controller.teardown?.())
})

// A refresh morph leaves an element marked data-refresh="keep" as it is (the Inbox's decision pane,
// so a reason being typed survives), unless the incoming copy is marked "replace" (a refused
// decision showing its errors). An element by another id is replaced as usual.
document.addEventListener("turbo:before-morph-element", (event) => {
  const incoming = event.detail?.newElement
  if (event.target.dataset?.refresh && incoming?.dataset?.refresh === "keep") event.preventDefault()
})

window.Stimulus = application
