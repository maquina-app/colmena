import { Controller } from "@hotwired/stimulus"

const DAY = 24 * 60 * 60
const UNITS = [["day", DAY], ["hour", 60 * 60], ["minute", 60], ["second", 1]]

// <time datetime="2026-11-29T15:00:00Z" data-controller="relative-time">29 nov 2026, 9:00</time>
// Under 24 h it shows "hace 3 min" / "3 min ago" in the page's language; older times keep the
// server's absolute text. teardown() puts that text back before Turbo caches the page. A page
// that morphs (the runs list's refresh) writes the server's text back without reconnecting:
// data-action="turbo:morph-element->relative-time#morphed" formats it again.
export default class extends Controller {
  connect() {
    this.serverText = this.element.textContent
    this.format = new Intl.RelativeTimeFormat(document.documentElement.lang, { numeric: "auto", style: "short" })
    this.refresh()
    this.interval = setInterval(() => this.refresh(), 30_000)
  }

  disconnect() {
    clearInterval(this.interval)
  }

  teardown() {
    this.element.textContent = this.serverText
  }

  morphed() {
    this.serverText = this.element.textContent
    this.refresh()
  }

  refresh() {
    const seconds = Math.round((Date.parse(this.element.getAttribute("datetime")) - Date.now()) / 1000)
    if (Number.isNaN(seconds) || Math.abs(seconds) >= DAY) return this.teardown()

    const [unit, size] = UNITS.find(([, size]) => Math.abs(seconds) >= size) ?? UNITS.at(-1)
    this.element.textContent = this.format.format(Math.trunc(seconds / size), unit)
  }
}
