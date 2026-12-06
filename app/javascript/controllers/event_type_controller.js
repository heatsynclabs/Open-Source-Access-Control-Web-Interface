import { Controller } from "@hotwired/stimulus"

// The event request form: shows the questions and hints for the kind of
// event chosen (data-types lists the kinds an element is for). Until a kind
// is chosen, the class-only questions stay out of the way. Without
// JavaScript everything shows.
export default class extends Controller {
  static targets = ["only"]

  connect() {
    this.show()
  }

  show() {
    // Only the kind's own buttons: the form has other radio buttons (Host needed).
    const chosen = this.element.querySelector("input[type=radio][name$='[event_type]']:checked")
    const kind = chosen ? chosen.value : "other"
    this.onlyTargets.forEach((element) => {
      element.hidden = !element.dataset.types.split(" ").includes(kind)
    })
  }
}
