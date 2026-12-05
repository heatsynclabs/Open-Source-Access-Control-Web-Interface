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
    const chosen = this.element.querySelector("input[type=radio]:checked")
    const kind = chosen ? chosen.value : "other"
    this.onlyTargets.forEach((element) => {
      element.hidden = !element.dataset.types.split(" ").includes(kind)
    })
  }
}
