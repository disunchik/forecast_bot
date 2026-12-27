class Player < ApplicationRecord
  has_many :forecast_scorers, dependent: :restrict_with_error
  has_many :forecast_assists, dependent: :restrict_with_error
  has_many :scored_match_goals, class_name: "MatchGoal", foreign_key: :scorer_id, dependent: :restrict_with_error
  has_many :assisted_match_goals, class_name: "MatchGoal", foreign_key: :assist_id, dependent: :restrict_with_error

  scope :active, -> { where(active: true).order(:name) }
  scope :inactive, -> { where(active: false).order(:name) }

  # Reject malformed form IDs instead of coercing e.g. "12x" into player 12.
  def self.parse_id(value)
    value.to_i if value.to_s.match?(/\A[1-9]\d{0,17}\z/)
  end

  validates :roma_profile_key, uniqueness: true, format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/ }, allow_nil: true

  validates :name, presence: true, uniqueness: { case_sensitive: false }
end
