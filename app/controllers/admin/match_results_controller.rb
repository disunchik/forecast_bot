module Admin
  class MatchResultsController < BaseController
    before_action :set_match
    before_action :set_result

    def edit
      prepare_form
    end

    def update
      if @result.confirmed?
        redirect_to admin_match_path(@match), alert: "Сначала откатите подтверждённый результат."
        return
      end

      SeasonTransaction.call(@match.season) do
        @match.reload
        @result.reload
        @result.match = @match
        if Time.current < @match.forecast_closes_at || @match.cancelled? || @match.postponed?
          raise MatchConfirmationService::Error, "Фактический результат можно вводить после дедлайна для состоявшегося матча."
        end
        AdminStateToken.verify!(params[:state_token], scope: "result_edit", id: @result.id, state: MatchAuditSnapshot.result(@result))
        raise MatchConfirmationService::Error, "Сначала откатите подтверждённый результат" if @result.confirmed?
        before = MatchAuditSnapshot.result(@result)
        @goal_rows = submitted_goals
        @result.update!(result_params.reverse_merge(first_score: nil).merge(state: :draft))
        save_goals!
        save_temporary_answers!
        @result.validate_correct_answers!
        AuditLogger.record!(admin: current_user, action: "match_result.update", auditable: @result,
                            details: { before: before, after: MatchAuditSnapshot.result(@result) })
      end
      redirect_to edit_admin_match_result_path(@match), notice: "Черновик результата сохранён."
    rescue ActiveRecord::RecordInvalid => e
      @result.errors.merge!(e.record.errors) unless e.record == @result
      @match.reload
      prepare_form
      render :edit, status: :unprocessable_entity
    rescue MatchConfirmationService::Error, AdminStateToken::Error => e
      redirect_to edit_admin_match_result_path(@match), alert: e.message
    end

    def preview
      SeasonTransaction.call(@match.season) do
        @match.reload
        @result.reload
        @result.match = @match
        @rows = MatchConfirmationService.new(match_result: @result, admin: current_user).preview
        @confirmation_token = AdminStateToken.issue(scope: "result_confirm", id: @match.id, state: confirmation_state)
      end
      redirect_to preview_admin_match_result_path(@match), status: :see_other if request.post?
    rescue MatchConfirmationService::Error, ActiveRecord::RecordInvalid => e
      redirect_to edit_admin_match_result_path(@match), alert: e.message
    end

    def confirm
      SeasonTransaction.call(@match.season) do
        AdminStateToken.verify!(params[:state_token], scope: "result_confirm", id: @match.id, state: confirmation_state)
        MatchConfirmationService.new(match_result: @result, admin: current_user).confirm!
      end
      redirect_to admin_match_path(@match), notice: "Результат подтверждён и таблица пересчитана."
    rescue MatchConfirmationService::Error, ActiveRecord::RecordInvalid, AdminStateToken::Error => e
      redirect_to edit_admin_match_result_path(@match), alert: e.message
    end

    private
      def set_match
        @match = Match.find(params[:match_id])
      end

      def set_result
        @result = @match.match_result
        return if @result

        SeasonTransaction.call(@match.season) do
          @match.reload
          @result = @match.match_result || @match.build_match_result
          @result.save! unless @result.persisted?
        end
      end

      def prepare_form
        @state_token = AdminStateToken.issue(scope: "result_edit", id: @result.id, state: MatchAuditSnapshot.result(MatchResult.find(@result.id)))
        @players = Player.active.to_a
        @goal_rows ||= @result.goals.map do |goal|
          { scorer_value: goal.own_goal? ? "own_goal" : goal.scorer_id.to_s, assist_value: goal.assist_id&.to_s || "none" }
        end
        @inactive_names = Player.inactive.where(id: @goal_rows.flat_map(&:values)).pluck(:id, :name).to_h
        @question_voided = params.key?(:match_result) ? params[:question_voided] == "1" : @match.temporary_question&.voided?
        question = @match.temporary_question
        @text_answers = if question&.text?
                          answers = @match.forecasts.where.not(temporary_answer_text: [ nil, "" ]).pluck(:temporary_answer_text).map(&:strip).reject(&:blank?)
                          answers.group_by { |answer| TemporaryQuestionAcceptedAnswer.normalize(answer) }.values.map(&:first).sort
        else
                          []
        end
      end

      def confirmation_state
        { match: MatchAuditSnapshot.match_state(@match), rules: @result.reload.scoring_snapshot.presence || ScoringRule.snapshot,
          achievements: Achievement.order(:id).map(&:attributes), awards: UserAchievement.order(:id).pluck(:id) }
      end

      def result_params
        params.require(:match_result).permit(:halftime_roma, :halftime_opponent, :fulltime_roma, :fulltime_opponent, :first_score)
      end

      def submitted_goals
        rows = params[:goals]
        rows = rows.values if rows.is_a?(ActionController::Parameters)
        Array(rows).map do |row|
          unless row.is_a?(ActionController::Parameters)
            raise MatchConfirmationService::Error, "Некорректная запись гола"
          end
          { scorer_value: row[:scorer_value].to_s, assist_value: row[:assist_value].to_s }
        end
      end

      def save_goals!
        @result.goals.destroy_all
        @goal_rows.each_with_index do |row, index|
          scorer, assist = row.values_at(:scorer_value, :assist_value)
          own_goal = scorer == "own_goal"
          unless (own_goal || Player.parse_id(scorer)) && (assist.in?([ "", "none" ]) || Player.parse_id(assist))
            @result.errors.add(:base, "Гол №#{index + 1}. Проверьте автора гола и ассистента.")
            raise ActiveRecord::RecordInvalid, @result
          end
          goal = @result.goals.build(
            scorer_id: own_goal ? nil : scorer, own_goal: own_goal,
            assist_id: assist.in?([ "", "none" ]) ? nil : assist,
            no_assist: !own_goal && assist == "none", position: index
          )
          unless goal.save
            @result.errors.add(:base, "Гол №#{index + 1}. #{goal.errors.full_messages.join(". ")}")
            raise ActiveRecord::RecordInvalid, @result
          end
        end
      end

      def save_temporary_answers!
        question = @match.temporary_question
        return unless question

        question.update!(voided: !!ActiveModel::Type::Boolean.new.cast(params[:question_voided]))
        question.options.update_all(correct: false)
        question.accepted_answers.destroy_all
        return if question.voided?

        if question.choice?
          ids = Array(params[:correct_option_ids]).reject(&:blank?).map(&:to_s).uniq
          unless (ids - question.options.pluck(:id).map(&:to_s)).empty?
            @result.errors.add(:base, "Варианты ответа изменились. Проверьте временный вопрос.")
            raise ActiveRecord::RecordInvalid, @result
          end
          question.options.where(id: ids).update_all(correct: true)
        else
          Array(params[:correct_text_answers]).reject(&:blank?).each do |text|
            question.accepted_answers.create!(answer_text: text)
          end
        end
      end
  end
end
