# Recognise only complete, unambiguous prompts. Arbitrary questions are manual.
class ScoreQuestion
  PERIODS = {
    "" => "fulltime", "в матче" => "fulltime", "за матч" => "fulltime",
    "в первом тайме" => "halftime", "в 1-м тайме" => "halftime", "в 1 тайме" => "halftime",
    "к перерыву" => "halftime", "до перерыва" => "halftime"
  }.freeze
  CONFLICT = "Ответ противоречит счёту. Исправьте ответ или счёт."

  def self.for(question)
    return unless question && !question.voided?

    text = normalize(question.text)
    teams = { "рома" => "roma", "соперник" => "opponent", normalize(question.match.opponent) => "opponent" }
    case text
    when /\A(забьет ли|сколько (?:мячей|голов) забьет) (.+)\z/
      kind = $1 == "забьет ли" ? "goal" : "count"
      subject = $2
      teams.each do |team, side|
        PERIODS.each do |suffix, period|
          return new(kind, side, period) if subject == [ team, suffix ].join(" ").strip
        end
      end
      nil
    when /\A(?:обе (?:команды )?забьют|забьют ли обе(?: команды)?)(.*)\z/
      period = PERIODS[$1.strip]
      new("both", nil, period) if period
    end
  end

  def self.normalize(text)
    text.to_s.downcase.tr("ё", "е").delete("«»\"").squish.sub(/[?!.]+\z/, "").strip
  end

  def initialize(kind, side, period)
    @kind, @side, @period = kind, side, period
  end

  def spec
    { kind: @kind, side: @side, period: @period }
  end

  def conflict?(score, answer)
    answer = self.class.normalize(answer)
    roma, opponent = %w[roma opponent].map do |side|
      half = score.public_send("halftime_#{side}")
      full = score.public_send("fulltime_#{side}")
      return false unless half && full && half.between?(0, full)

      @period == "halftime" ? half : full
    end
    goals = @side == "roma" ? roma : opponent
    return answer.match?(/\A[0-9]+\z/) && answer.to_i != goals if @kind == "count"
    return false unless %w[да нет].include?(answer)

    positive = @kind == "both" ? roma.positive? && opponent.positive? : goals.positive?
    positive != (answer == "да")
  end
end
