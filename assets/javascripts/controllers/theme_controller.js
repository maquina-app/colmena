import { Controller } from "@hotwired/stimulus"

// Flips the effective theme on <html data-theme> and remembers it in the colmena_theme cookie,
// which the server reads to render data-theme on the next page. "system" resolves through
// prefers-color-scheme, so the first click always lands on the opposite of what is showing.
export default class extends Controller {
  toggle() {
    const root = document.documentElement
    const theme = this.#effectiveTheme(root.dataset.theme) === "dark" ? "light" : "dark"

    root.dataset.theme = theme
    document.cookie = `colmena_theme=${theme}; path=/; max-age=31536000; SameSite=Lax`
  }

  #effectiveTheme(theme) {
    if (theme === "light" || theme === "dark") return theme

    return matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light"
  }
}
