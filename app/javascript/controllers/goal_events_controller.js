import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["list", "template", "count", "previewHint"]

  connect() {
    this.index = this.listTarget.children.length
    this.sync()
  }

  add() {
    const html = this.templateTarget.innerHTML.replaceAll("NEW_INDEX", this.index++)
    this.listTarget.insertAdjacentHTML("beforeend", html)
    this.changed()
    this.listTarget.lastElementChild.querySelector("select").focus()
  }

  remove(event) {
    event.currentTarget.closest(".goal-row")?.remove()
    this.changed()
  }

  changed() {
    const preview = document.getElementById("result-preview")
    if (preview) {
      preview.disabled = true
      this.previewHintTarget.textContent = "Сохраните изменения перед расчётом."
    }
    this.sync()
  }

  sync() {
    const rows = this.listTarget.children
    const goals = this.element.querySelector("[data-first-score-target=fulltimeRoma]").value
    this.countTarget.textContent = goals === "" ? "" : `Добавлено голов: ${rows.length} из ${goals}.` +
      (rows.length === Number(goals) ? "" : " Для расчёта число голов должно совпасть со счётом.")
    for (const row of rows) {
      const scorerField = row.querySelector("[data-role=scorer]")
      const assist = row.querySelector("[data-role=assist]")
      if (!scorerField || !assist) continue
      const scorer = scorerField.value
      assist.disabled = scorer === "own_goal"
      if (assist.disabled || (scorer && assist.value === scorer)) assist.value = "none"
      for (const field of [scorerField, assist]) {
        const warning = field.parentElement.querySelector(".field-feedback")
        if (warning) warning.hidden = Boolean(field.value) || field.disabled
      }
      for (const option of assist.options) {
        if (option.value) option.disabled = option.value === scorer
      }
    }
  }
}
