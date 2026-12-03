// Every module comes from config/importmap.rb. No Node, no bundler.
import "@hotwired/turbo"
import { Application } from "stimulus"
import { eagerLoadControllersFrom } from "stimulus-loading"

const application = Application.start()

// Registers every assets/javascripts/controllers/**/*_controller.js pinned in the import map:
// foo_bar_controller.js → "foo-bar", admin/user_controller.js → "admin--user".
eagerLoadControllersFrom("controllers", application)

window.Stimulus = application
