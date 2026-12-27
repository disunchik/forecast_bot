import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["halftimeRoma", "halftimeOpponent", "fulltimeRoma", "fulltimeOpponent", "choice", "hint", "scoreError"]

  connect() { this.update() }

  update() {
    const fields = [this.halftimeRomaTarget, this.halftimeOpponentTarget, this.fulltimeRomaTarget, this.fulltimeOpponentTarget]
    const scores = fields.map(field => field.value === "" ? NaN : Number(field.value))
    const [hr, ho, fr, fo] = scores
    const messages = fields.map((field, i) => {
      let message = ""
      if (field.value !== "" && (!Number.isInteger(scores[i]) || scores[i] < 0 || field.validity.rangeOverflow)) {
        message = field.max ? `Введите целое число от 0 до ${field.max}.` : "Введите целое число от 0."
      } else if (i < 2 && scores[i] > scores[i + 2]) {
        message = "К перерыву голов больше, чем за весь матч."
      }
      field.setCustomValidity(message)
      field.setAttribute("aria-invalid", String(Boolean(message)))
      const feedback = field.dataset.feedback && document.getElementById(field.dataset.feedback)
      if (feedback) feedback.textContent = message
      return message
    })
    if (this.hasScoreErrorTarget) this.scoreErrorTarget.textContent = messages.find(Boolean) || ""
    let automatic = null
    const ready = scores.every(Number.isInteger) && !messages.some(Boolean)
    if (ready) {
      if (fr === 0 && fo === 0) automatic = "nobody"
      else if (fo === 0 || (hr > 0 && ho === 0)) automatic = "roma"
      else if (fr === 0 || (ho > 0 && hr === 0)) automatic = "opponent"
    }
    this.choiceTargets.forEach(choice => {
      choice.disabled = automatic !== null && choice.value !== automatic
      if (automatic !== null) choice.checked = choice.value === automatic
      if (automatic === null && this.previousAutomatic) choice.checked = false
      if (automatic === null && choice.value === "nobody") {
        choice.disabled = true
        choice.checked = false
      }
    })
    this.previousAutomatic = automatic
    this.hintTarget.textContent = !ready ? "Заполните и проверьте счёт обеих команд." : automatic === null
      ? "По этому счёту первый гол не определяется. Выберите команду."
      : "Первый гол определён автоматически по счёту команд."
  }
}
