// Turbo and Stimulus are vendored ES modules, mapped by the import map in the layout.
// No Node, no bundler.
import "@hotwired/turbo"
import { Application } from "stimulus"
import { registerControllers } from "controllers"

const application = Application.start()
registerControllers(application)

window.Stimulus = application
