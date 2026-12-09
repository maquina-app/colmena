import { Controller } from "@hotwired/stimulus"

// The schedule section's "cron-preview" turbo-frame: 400 ms after the cron or the time zone
// changes, points the frame at /triggers/preview?cron=…&tz=…, which renders the plain-language
// schedule and the next three times.
export default class extends Controller {
  static targets = ["cron", "zone", "frame"]
  static values = { url: String, paused: Boolean }

  disconnect() {
    clearTimeout(this.timer)
  }

  queue() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.load(), 400)
  }

  load() {
    const query = new URLSearchParams({ cron: this.cronTarget.value, tz: this.zoneTarget.value })
    if (this.pausedValue) query.set("paused", "1")
    // A lazy frame waits to be seen, and an empty one has no height to be seen with.
    this.frameTarget.loading = "eager"
    this.frameTarget.src = `${this.urlValue}?${query}`
  }
}
