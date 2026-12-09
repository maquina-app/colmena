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

// A dialog opened with showModal() lives in the top layer and makes the rest of the page inert.
// A refresh morph after a form inside it only strips its open attribute, which hides it but
// leaves it modal: no click lands until a hard reload. Close it properly before any render, and
// before a snapshot so a cached preview never carries one.
const closeModals = () => document.querySelectorAll("dialog:modal").forEach((dialog) => dialog.close())
document.addEventListener("turbo:before-render", closeModals)
document.addEventListener("turbo:before-cache", closeModals)

// A dialog the server renders open as a modal (data-dialog-open="modal": Activate right after an
// approval, a form's 422) comes up again with showModal(), so it gets the backdrop, focus and Esc,
// with the focus on its first wrong field. A visit fires turbo:load; a 422 only turbo:render.
const reopenModals = () => {
  document.querySelectorAll('dialog[data-dialog-open="modal"][open]').forEach((dialog) => {
    if (dialog.matches(":modal")) return
    dialog.close()
    dialog.showModal()
    dialog.querySelector("[aria-invalid='true']")?.focus()
  })
}
document.addEventListener("turbo:load", reopenModals)
document.addEventListener("turbo:render", reopenModals)

// A form re-rendered with errors (a 422) marks its first wrong field autofocus. Turbo renders that
// response in place and leaves the focus on the button that sent it, so move it there.
document.addEventListener("turbo:render", () => {
  const field = document.querySelector("[autofocus][aria-invalid='true']")
  if (field && document.activeElement !== field) field.focus()
})

// A refresh morph leaves an element marked data-refresh="keep" as it is (the Inbox's decision pane,
// so a reason being typed survives), unless the incoming copy is marked "replace" (a refused
// decision showing its errors). An element by another id is replaced as usual.
document.addEventListener("turbo:before-morph-element", (event) => {
  const incoming = event.detail?.newElement
  if (event.target.dataset?.refresh && incoming?.dataset?.refresh === "keep") event.preventDefault()
})

// Opening the runs list or a run marks failures seen (User#saw_runs!, #saw_failures!). Turbo
// prefetches a link on hover and then shows that response on click, so the server never sees a
// real visit: don't prefetch those pages.
const MARKS_SEEN = /^\/runs(\/\d+)?$/
document.addEventListener("turbo:before-prefetch", (event) => {
  const url = new URL(event.target.href, location.href)
  if (url.origin === location.origin && MARKS_SEEN.test(url.pathname)) event.preventDefault()
})

window.Stimulus = application
