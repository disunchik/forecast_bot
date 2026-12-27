import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["group", "question"]
  static values = { rule: Object }

  connect() { this.update() }

  update() {
    const goals = this.element.elements.forecast_fulltime_roma
    const limit = goals.value !== "" && goals.validity.valid ? goals.valueAsNumber : 0
    this.groupTargets.forEach(group => this.updateGroup(group, limit, goals.value))
    if (this.hasQuestionTarget && this.hasRuleValue) this.checkAnswer()
  }

  updateGroup(group, limit, raw) {
    const boxes = Array.from(group.querySelectorAll("input[type=checkbox]"))
    const selected = boxes.filter(box => box.checked)
    const excess = selected.length - limit
    const unavailable = selected.filter(box => box.dataset.unavailable === "true")
    const status = group.querySelector(".selection-status")
    let message = `Выбрано: ${selected.length} из ${limit}.`
    let error = ""
    if (unavailable.length) error = "Снимите отметки с недоступных игроков."
    else if (excess > 0) error = `Лишних отметок: ${excess}. Снимите их или исправьте итоговый счёт Ромы.`
    else if (!limit) message = raw === "0" ? "У Ромы нет голов. Выбор недоступен." : "Сначала укажите итоговый счёт Ромы."
    else if (!excess) message += " Чтобы заменить вариант, снимите отметку."
    const text = [message, error].join(" ").trim()
    if (status.textContent !== text) status.textContent = text
    status.classList.toggle("field-feedback", Boolean(error))
    boxes.forEach(box => {
      box.disabled = !box.checked && (box.dataset.unavailable === "true" || excess >= 0)
      box.setCustomValidity(error && box === (unavailable[0] || selected[0]) ? error : "")
      if (!box.checked && box.dataset.unavailable === "true") {
        const label = box.labels[0].querySelector(".muted")
        label.textContent = label.textContent.replace(" · снимите отметку", "")
      }
    })
  }

  checkAnswer() {
    const { kind, side, period } = this.ruleValue
    const field = this.questionTarget.querySelector("input:checked, input[type=text]")
    const feedback = this.questionTarget.querySelector("#answer-feedback")
    this.questionTarget.querySelectorAll("input").forEach(input => input.setCustomValidity(""))
    feedback.textContent = ""
    if (!field) return
    const answer = (field.dataset.answer || field.value).trim().toLowerCase().replace(/[«»"]/g, "").replace(/[?!.]+$/, "").trim()
    const goals = team => {
      const half = this.element.elements["forecast_halftime_" + team].valueAsNumber
      const full = this.element.elements["forecast_fulltime_" + team].valueAsNumber
      if (period === "halftime") return half
      return full
    }
    const values = (kind === "both" ? ["roma", "opponent"] : [side]).map(goals)
    if (!values.every(value => Number.isInteger(value) && value >= 0)) return
    const conflict = kind === "count" ? /^\d+$/.test(answer) && Number(answer) !== values[0] :
      ["да", "нет"].includes(answer) && (answer === "да") !== values.every(value => value > 0)
    if (conflict) {
      feedback.textContent = "Ответ противоречит счёту. Исправьте ответ или счёт."
      field.setCustomValidity(feedback.textContent)
    }
  }
}
