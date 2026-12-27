class MatchGoal < ApplicationRecord
  belongs_to :match_result
  belongs_to :scorer, class_name: "Player", optional: true
  belongs_to :assist, class_name: "Player", optional: true

  validate :active_participants
  validate :scorer_consistency
  validate :assist_consistency

  private
    def active_participants
      [ scorer_id, assist_id ].compact.each do |id|
        errors.add(:base, "Выберите активного футболиста Ромы") unless Player.active.exists?(id: id)
      end
    end

    def scorer_consistency
      errors.add(:base, "Для автогола нельзя выбирать автора Ромы") if own_goal? && scorer_id.present?
      errors.add(:base, "Выберите автора гола или автогол") if !own_goal? && scorer_id.blank?
    end

    def assist_consistency
      if own_goal?
        errors.add(:base, "У автогола не может быть ассистента") if assist_id.present? || no_assist?
        return
      end

      if no_assist == assist_id.present?
        errors.add(:base, "Выберите ассистента или вариант «Без голевой передачи»")
      end
      errors.add(:base, "Игрок не может отдать голевую передачу самому себе") if scorer_id.present? && scorer_id == assist_id
    end
end
