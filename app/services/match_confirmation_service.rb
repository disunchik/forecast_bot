class MatchConfirmationService
  class Error < StandardError; end

  attr_reader :match_result

  def initialize(match_result:, admin:)
    @match_result = match_result
    @match = match_result.match
    @admin = admin
  end

  def preview
    validate_result!
    ranked_rows
  end

  def confirm!
    SeasonTransaction.call(@match.season) do
      match_result.reload
      @match.reload
      validate_result!
      raise Error, "Результат уже подтверждён" if match_result.confirmed?
      match_result.scoring_snapshot = ScoringRule.snapshot if match_result.scoring_snapshot.blank?
      rows = ranked_rows
      ensure_balances!
      persist_scores!(rows)
      spend_stakes!(rows)
      award_placement_gold!(rows)

      match_result.update!(state: :confirmed, confirmed_by: @admin, confirmed_at: Time.current)
      @match.update!(status: :finished)
      ensure_balances!
      balances = User.joins(:forecasts).where(forecasts: { match_id: @match.season.matches.select(:id) }).distinct.to_h do |user|
        [ user.id.to_s, user.gold_points_balance(@match.season) ]
      end
      match_result.update!(gold_balances_snapshot: balances)
      # A postponed earlier match can be confirmed after later ones. Rebuild the
      # derived tables in season-number order without touching their paid gold.
      @match.season.matches.joins(:match_result)
            .where(match_results: { state: :confirmed })
            .where("matches.forecast_number >= ?", @match.forecast_number)
            .order(:forecast_number).each do |match|
        StandingsCalculator.new(match: match).rebuild_snapshot!
      end

      AutomaticAchievementsService.for_match!(match: @match, admin: @admin)

      AuditLogger.record!(admin: @admin, action: "match_result.confirm", auditable: match_result,
                          details: { match_id: @match.id, forecast_number: @match.forecast_number, rules: match_result.scoring_snapshot })
    end
  end

  private
    def validate_result!
      raise Error, "Сезон завершён. Для исправления сначала откатите результаты." if @match.season.reload.completed?
      raise Error, "Дождитесь закрытия приёма прогнозов" if Time.current < @match.forecast_closes_at
      raise Error, "Перенесённый матч нельзя рассчитывать" if @match.postponed?
      raise Error, "Отменённый матч нельзя рассчитывать" if @match.cancelled?
      raise ActiveRecord::RecordInvalid, match_result unless match_result.valid?
      match_result.goals.reload.each_with_index do |goal, index|
        unless goal.valid?
          raise Error, "Гол №#{index + 1}. #{goal.errors.full_messages.join(". ")}"
        end
      end
      match_result.validate_correct_answers!
      if match_result.goals.size != match_result.fulltime_roma
        raise Error, "Количество голов Ромы не совпадает с итоговым счётом"
      end
      if @match.season.matches.where("forecast_number < ? AND kickoff_at <= ?", @match.forecast_number, @match.kickoff_at).where.not(status: [ :finished, :cancelled, :postponed ]).exists?
        raise Error, "Сначала подтвердите или отмените более ранние матчи сезона"
      end
    end

    def ensure_balances!
      @match.forecasts.includes(:user).each do |forecast|
        user = forecast.user
        if user.gold_points_balance(@match.season) < user.reserved_gold_points(@match.season)
          raise Error, "У #{user.nickname} недостаточно золотых баллов для ставок. Изменения отменены."
        end
      end
    end

    def ranked_rows
      rows = @match.forecasts.includes(:user, :scorers, :forecast_assists).map do |forecast|
        { forecast: forecast, values: ForecastCalculator.new(forecast: forecast, match_result: match_result).calculate }
      end

      rows.sort_by! do |row|
        f = row[:forecast]
        v = row[:values]
        [
          -v[:total_points],
          -(v[:fulltime_difference_points] + v[:fulltime_exact_points] + v[:roma_no_goal_points] + v[:nil_nil_points]),
          -(v[:halftime_difference_points] + v[:halftime_exact_points]),
          -v[:first_score_points],
          -v[:outcome_points],
          -v[:scorer_points],
          -v[:assist_points],
          -v[:temporary_question_points],
          f.submitted_at.to_f,
          f.id
        ]
      end

      rows.each_with_index { |row, index| row[:placement] = index + 1 }
      rows
    end

    def persist_scores!(rows)
      match_result.forecast_scores.destroy_all
      rows.each do |row|
        ForecastScore.create!(
          row[:values].merge(
            forecast: row[:forecast],
            match_result: match_result,
            placement: row[:placement]
          )
        )
      end
    end

    def spend_stakes!(rows)
      if GoldPointTransaction.where(match: @match, kind: [ :stake, :stake_refund ]).group(:user_id).sum(:amount).values.any?(&:nonzero?)
        raise Error, "Предыдущее списание ставки не откачено. Повторное списание запрещено."
      end

      rows.each do |row|
        forecast = row[:forecast]
        next if forecast.gold_points_stake.zero?

        GoldPointTransaction.create!(
          user: forecast.user,
          season: @match.season,
          match: @match,
          kind: :stake,
          amount: -forecast.gold_points_stake,
          note: "Ставка в золотых баллах на матч №#{@match.forecast_number}"
        )
      end
    end

    def award_placement_gold!(rows)
      rewards = {
        1 => match_result.scoring_snapshot.fetch("placement_first", 3),
        2 => match_result.scoring_snapshot.fetch("placement_second", 2),
        3 => match_result.scoring_snapshot.fetch("placement_third", 1)
      }

      rows.first(3).each do |row|
        next unless row[:values][:total_points].positive?

        # Previously granted gold is protected from administrative corrections.
        # Pay only an increase; repeat confirmations must not pay it again.
        already_paid = GoldPointTransaction.placement.where(match: @match, season: @match.season, user: row[:forecast].user).sum(:amount)
        amount = rewards[row[:placement]].to_i - already_paid
        next unless amount.positive?

        GoldPointTransaction.create!(
          user: row[:forecast].user,
          season: @match.season,
          match: @match,
          kind: :placement,
          amount: amount,
          note: "#{already_paid.positive? ? 'Доплата за ' : ''}#{row[:placement]} место в матче №#{@match.forecast_number}"
        )
      end
    end
end
