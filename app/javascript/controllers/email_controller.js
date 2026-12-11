import { Controller } from "@hotwired/stimulus"

// Assembles an email address in the browser so that it never appears in the
// page source in harvestable form.  The address is stored reversed.
//
//   <a data-controller="email" data-email-reversed-value="moc.elpmaxe@resu"
//      data-email-params-value="subject=Hello">Email me</a>
//
// On an <a> element, sets the href to a mailto: link (with optional params).
// On any other element, replaces its text with the address.
export default class extends Controller {
  static values = { reversed: String, params: String }

  connect() {
    const address = this.reversedValue.split("").reverse().join("")

    if (this.element.tagName === "A") {
      const params = this.paramsValue ? `?${this.paramsValue}` : ""
      this.element.href = `mailto:${address}${params}`
    } else {
      this.element.textContent = address
    }
  }
}
