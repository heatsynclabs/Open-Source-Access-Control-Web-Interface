import { Controller } from "@hotwired/stimulus"

// A read-only field and a button that copies its text. Where the browser
// will not copy (an old browser, or not https), the text is selected so
// the person can copy it themselves.
export default class extends Controller {
  static targets = ["source", "button"]

  select() {
    this.sourceTarget.select()
  }

  async copy() {
    const label = this.buttonTarget.querySelector("span")
    try {
      await navigator.clipboard.writeText(this.sourceTarget.value)
      label.textContent = "Copied"
    } catch {
      this.select()
      label.textContent = "Press Ctrl+C or Cmd+C"
    }
    clearTimeout(this.timer)
    this.timer = setTimeout(() => { label.textContent = "Copy link" }, 4000)
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
