require "test_helper"
require_relative "../support/domain_test_helper"

class PilotValidationTest < ActionDispatch::IntegrationTest
  include DomainTestHelper

  setup do
    setup_domain
    @player = Player.create!(name: "Футболист")
    @partner = Player.create!(name: "Партнёр")
  end

  test "all score fields have a ceiling and Russian errors even without a browser" do
    sign_in_as(@user)
    get new_match_forecast_path(@match)
    assert_select ".score-fields input[min='0'][max='8']", count: 4
    %i[halftime_roma halftime_opponent fulltime_roma fulltime_opponent].each do |field|
      [ -1, 9, 44, "0.5", "", "1e2" ].each do |value|
        post match_forecasts_path(@match), params: { forecast: forecast_attributes(field => value) }
        assert_response :unprocessable_entity
        assert_select "[role=alert] li" do |messages|
          assert_no_match(/[a-z]/i, messages.map(&:text).join)
        end
      end
    end
    assert_empty @user.forecasts
    post match_forecasts_path(@match), params: { forecast: forecast_attributes(fulltime_roma: 8, fulltime_opponent: 8, first_score: "opponent") }
    assert_redirected_to root_path
    forecast = @user.forecasts.sole
    patch match_forecast_path(@match, forecast), params: { forecast: forecast_attributes(fulltime_opponent: 9) }
    assert_response :unprocessable_entity
    assert_equal 8, forecast.reload.fulltime_opponent
  end

  test "away predictions must agree with the yes or no answer and preserve the saved forecast on error" do
    @match.update!(venue: :away)
    question = @match.create_temporary_question!(question_type: :choice, text: "Забьёт ли Рома в первом тайме?", points: 2)
    yes, no = %w[Да Нет].map { |text| question.options.create!(text: text) }
    sign_in_as(@user)
    attrs = forecast_attributes(halftime_roma: 1, fulltime_roma: 2, temporary_question_option_id: no.id)
    post match_forecasts_path(@match), params: { forecast: attrs }
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /противоречит/
    assert_select "input[value='#{no.id}'][checked]"
    post match_forecasts_path(@match), params: { forecast: attrs.merge(temporary_question_option_id: yes.id) }
    assert_redirected_to root_path
    forecast = @user.forecasts.sole
    saved = forecast.attributes
    patch match_forecast_path(@match, forecast), params: { forecast: attrs.merge(halftime_roma: 0, temporary_question_option_id: yes.id) }
    assert_response :unprocessable_entity
    assert_equal saved, forecast.reload.attributes
  end

  test "inactive picks warn only their owner until deadline and are removed only on successful edit" do
    forecast = make_forecast(fulltime_roma: 1)
    forecast.forecast_scorers.create!(player: @player)
    forecast.forecast_assists.create!(player: @partner)
    sign_in_as(@user)
    @player.update!(active: false)
    @partner.update!(active: false)
    [ root_path, profile_path, match_forecast_path(@match, forecast), edit_match_forecast_path(@match, forecast) ].each do |path|
      get path
      assert_select ".roster-warning", text: /Футболист/
      assert_select ".roster-warning", text: /Партнёр/
    end
    assert_select "#scorer_#{@player.id}[checked]"
    assert_select "#assist_#{@partner.id}[checked]"
    patch match_forecast_path(@match, forecast), params: { forecast: forecast_attributes(fulltime_roma: 1, scorer_ids: [ @player.id ]) }
    assert_response :unprocessable_entity
    assert_equal [ @player.id ], forecast.reload.scorer_ids
    assert_equal [ @partner.id ], forecast.assist_player_ids
    @partner.update!(active: true)
    patch match_forecast_path(@match, forecast), params: { forecast: forecast_attributes(fulltime_roma: 1, scorer_ids: [ @partner.id ]) }
    assert_redirected_to root_path
    get root_path
    assert_select ".roster-warning", count: 0
    @partner.update!(active: false)
    @match.update!(kickoff_at: 1.hour.from_now)
    get match_forecast_path(@match, forecast)
    assert_select ".roster-warning", count: 0
    assert_select "dd", text: @partner.name
  end

  test "draft form and direct writes reject archived unknown and malformed event participants" do
    sign_in_as(@admin)
    @match.update!(kickoff_at: 1.day.ago)
    result = draft_result(fulltime_roma: 1)
    result.goals.create!(scorer: @player, no_assist: true)
    @partner.update!(active: false)
    get edit_admin_match_result_path(@match)
    assert_select "option[value='#{@partner.id}']", count: 0
    [ [ @partner.id, "none" ], [ @player.id, @partner.id ], [ "99999999", "none" ],
      [ "#{@player.id}x", "none" ], [ @player.id, @player.id ], [ "own_goal", @player.id ], [ "", @player.id ] ].each do |scorer, assist|
      submit_result(scorer, assist)
      assert_response :unprocessable_entity
      assert_equal [ [ @player.id, nil ] ], result.reload.goals.pluck(:scorer_id, :assist_id)
    end
    assert_empty AuditLog.where(action: "match_result.update")
    submit_result("own_goal", "none")
    assert_redirected_to edit_admin_match_result_path(@match)
    assert result.reload.goals.sole.own_goal?
  end

  test "archiving after preview blocks confirmation with no side effects and restoring permits retry" do
    sign_in_as(@admin)
    @match.update!(kickoff_at: 1.day.ago)
    make_forecast(fulltime_roma: 1)
    result = draft_result(fulltime_roma: 1)
    result.goals.create!(scorer: @player, assist: @partner)
    get preview_admin_match_result_path(@match)
    assert_response :success
    token = css_select("input[name=state_token]").first["value"]
    @partner.update!(active: false)
    post confirm_admin_match_result_path(@match), params: { state_token: token }
    assert_redirected_to edit_admin_match_result_path(@match)
    assert_not result.reload.confirmed?
    assert_empty result.forecast_scores
    assert_empty @match.gold_point_transactions
    get preview_admin_match_result_path(@match)
    assert_redirected_to edit_admin_match_result_path(@match)
    follow_redirect!
    assert_select ".goal-row", text: /Партнёр.*неактив/
    @partner.update!(active: true)
    get preview_admin_match_result_path(@match)
    assert_response :success
    post confirm_admin_match_result_path(@match), params: { state_token: css_select("input[name=state_token]").first["value"] }
    assert result.reload.confirmed?
    @player.update!(active: false)
    assert_equal @player.id, result.goals.sole.scorer_id
  end

  test "answers only follow unambiguous score questions and the named side" do
    question = @match.create_temporary_question!(question_type: :text, text: "Вопрос", points: 2)
    @match.update!(venue: :away)
    forecast = @user.forecasts.new(match: @match, submitted_at: Time.current,
      **forecast_attributes(halftime_roma: 1, fulltime_roma: 2, fulltime_opponent: 1))
    [
      [ "Забьет ли «Рома» в 1-м тайме?", "нет", " ДА " ],
      [ "Забьёт ли Inter в первом тайме?", "да", "нет" ],
      [ "Забьёт ли соперник?", "нет", "да" ],
      [ "Сколько голов забьёт Рома за матч?", "1", "2" ],
      [ "Сколько мячей забьёт соперник в первом тайме?", "1", "0" ],
      [ "Обе забьют?", "нет", "да" ],
      [ "Забьют ли обе команды в первом тайме?", "да", "нет" ]
    ].each do |text, wrong, right|
      question.update!(text: text)
      forecast.temporary_answer_text = wrong
      assert_not forecast.valid?, text
      assert_includes forecast.errors[:base], ScoreQuestion::CONFLICT
      forecast.temporary_answer_text = right
      assert forecast.valid?, text
    end
    [ "Забьёт ли Рома с пенальти?", "Забьёт ли Рома в первом тайме со штрафного?", "Сколько угловых подаст Рома?" ].each do |text|
      question.update!(text: text)
      forecast.temporary_answer_text = "Нет"
      assert forecast.valid?
    end
  end

  test "a contradictory correct answer rolls back the score, goals and question and can be corrected or voided" do
    sign_in_as(@admin)
    @match.update!(kickoff_at: 1.day.ago)
    question = @match.create_temporary_question!(question_type: :choice, text: "Забьёт ли Рома?", points: 2)
    yes, no = %w[Да Нет].map { |text| question.options.create!(text: text) }
    result = draft_result
    get edit_admin_match_result_path(@match)
    attrs = { match_result: forecast_attributes(fulltime_roma: 1).except(:gold_points_stake),
              goals: { "0" => { scorer_value: @player.id, assist_value: "none" } } }
    [ [ no.id ], [ yes.id, no.id ], [ 99999 ] ].each do |ids|
      patch admin_match_result_path(@match), params: attrs.merge(state_token: css_select("input[name=state_token]").first["value"], correct_option_ids: ids)
      assert_response :unprocessable_entity
      assert_select "input#match_result_fulltime_roma[value='1']"
      assert_select "#goal_0_scorer option[selected][value='#{@player.id}']"
      assert_select "#result-preview[disabled]"
      assert_equal 0, result.reload.fulltime_roma
      assert_empty result.goals
      assert_not no.reload.correct?
    end
    patch admin_match_result_path(@match), params: attrs.merge(state_token: css_select("input[name=state_token]").first["value"], correct_option_ids: [ yes.id ])
    assert_redirected_to edit_admin_match_result_path(@match)
    assert yes.reload.correct?
    no.update!(correct: true)
    get preview_admin_match_result_path(@match)
    assert_redirected_to edit_admin_match_result_path(@match)
    follow_redirect!
    patch admin_match_result_path(@match), params: attrs.merge(state_token: css_select("input[name=state_token]").first["value"], question_voided: "1")
    assert_redirected_to edit_admin_match_result_path(@match)
    assert question.reload.voided?
    get preview_admin_match_result_path(@match)
    assert_response :success
  end

  test "selection limits include no assist and malformed choices cannot reserve points" do
    sign_in_as(@user)
    fund(amount: 8)
    [
      { scorer_ids: [ @player.id ] }, { assist_player_ids: [ @player.id ] }, { no_assist: "1" },
      { fulltime_roma: 1, scorer_ids: [ @player.id, @partner.id ] },
      { fulltime_roma: 1, no_assist: "1", assist_player_ids: [ @player.id ] },
      { fulltime_roma: 1, scorer_ids: [ "#{@player.id}bad" ] },
      { fulltime_roma: 1, fulltime_opponent: 1, first_score: "wrong" }
    ].each do |attributes|
      post match_forecasts_path(@match), params: { forecast: forecast_attributes(gold_points_stake: 8, **attributes) }
      assert_response :unprocessable_entity
      assert_equal 8, @user.available_gold_points(@season)
    end
    post match_forecasts_path(@match), params: { forecast: forecast_attributes(fulltime_roma: 2, scorer_ids: [ @player.id, @player.id ],
      assist_player_ids: [ @partner.id ], no_assist: "1", gold_points_stake: 8) }
    assert_redirected_to root_path
    forecast = @user.forecasts.sole
    assert_equal [ @player.id ], forecast.scorer_ids
    assert_equal [ @partner.id ], forecast.assist_player_ids
    assert forecast.predicts_no_assist?
    assert_equal 0, @user.available_gold_points(@season)
  end

  test "an archive after publication preserves history during rollback and blocks a new calculation" do
    @match.update!(kickoff_at: 1.day.ago)
    result = draft_result(fulltime_roma: 1)
    result.goals.create!(scorer: @player, no_assist: true)
    make_forecast(fulltime_roma: 1)
    service = MatchConfirmationService.new(match_result: result, admin: @admin)
    service.confirm!
    @player.update!(active: false)
    sign_in_as(@admin)
    get edit_admin_match_result_path(@match)
    assert_select ".goal-row", text: /Футболист \(неактивен\)/
    assert_no_match "Выберите замену", response.body
    MatchRollbackService.new(season: @season, keep_through_number: 0, admin: @admin).call!
    assert_equal @player.id, result.reload.goals.sole.scorer_id
    assert_raises(MatchConfirmationService::Error) { service.confirm! }
    @player.update!(active: true)
    service.confirm!
    assert_equal 1, result.reload.forecast_scores.size
  end

  test "real scores over eight are allowed and incorrect half scores use Russian messages" do
    sign_in_as(@admin)
    @match.update!(kickoff_at: 1.day.ago)
    get edit_admin_match_result_path(@match)
    [ [ 10, :unprocessable_entity ], [ 9, :redirect ] ].each do |half, status|
      patch admin_match_result_path(@match), params: { state_token: css_select("input[name=state_token]").first["value"],
        match_result: forecast_attributes(halftime_opponent: half, fulltime_opponent: 9).except(:gold_points_stake) }
      assert_response status
      assert_select "[role=alert]", text: /Голы соперника в первом тайме/ if half == 10
    end
    assert_equal 9, @match.reload.match_result.fulltime_opponent
  end

  test "consumed limits stay separate, edits exclude this match and number 20 restarts both" do
    sign_in_as(@user)
    rule = ScoringRule.find_or_initialize_by(key: "player_mention_limit")
    rule.update!(label: "Лимит", value: 1)
    forecast = make_forecast(fulltime_roma: 1)
    forecast.forecast_scorers.create!(player: @player)
    forecast.forecast_assists.create!(player: @partner)
    get edit_match_forecast_path(@match, forecast)
    assert_select "#scorer_#{@player.id}[checked]:not([disabled])"
    assert_select "#assist_#{@partner.id}[checked]:not([disabled])"
    other = make_match(number: 19)
    get new_match_forecast_path(other)
    assert_select "#scorer_#{@player.id}[disabled]"
    assert_select "#assist_#{@player.id}:not([disabled])"
    assert_select "#assist_#{@partner.id}[disabled]"
    assert_select "#scorer_#{@partner.id}:not([disabled])"
    post match_forecasts_path(other), params: { forecast: forecast_attributes(fulltime_roma: 1, assist_player_ids: [ @partner.id ]) }
    assert_response :unprocessable_entity
    assert_select "#assist_#{@partner.id}[checked][data-unavailable=true]"
    get new_match_forecast_path(make_match(number: 20))
    assert_select "#scorer_#{@player.id}:not([disabled])"
    assert_select "#assist_#{@partner.id}:not([disabled])"
    assert_select "#scorer-period", text: /20 и далее/
  end

  test "duplicates, invalid numbers and mismatched passwords have no English validation fragments" do
    sign_in_as(@admin)
    post admin_players_path, params: { player: { name: @player.name } }
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /Имя игрока.*используется/
    invalid = User.new(nickname: "?", email_address: "oops", password: "abc", password_confirmation: "xyz")
    assert_not invalid.valid?
    assert_no_match(/[a-z]/i, invalid.errors.full_messages.join)
    assert_no_match(/[a-z]/i, Match.new.tap(&:valid?).errors.full_messages.join)
    assert_not TemporaryQuestion.new(match: @match, text: "Тест", question_type: "bad", points: "1.5").valid?
  end

  test "a stale match cannot submit a changed choice and invalid IDs cannot alias a valid answer" do
    sign_in_as(@user)
    question = @match.create_temporary_question!(question_type: :choice, text: "Кто забьёт?", points: 2)
    option = question.options.create!(text: "Игрок")
    [ "#{option.id}x", 999999 ].each do |id|
      post match_forecasts_path(@match), params: { forecast: forecast_attributes(temporary_question_option_id: id) }
      assert_response :unprocessable_entity
      assert_empty @user.forecasts
    end
  end

  private
    def submit_result(scorer, assist)
      get edit_admin_match_result_path(@match)
      patch admin_match_result_path(@match), params: {
        state_token: css_select("input[name=state_token]").first["value"],
        match_result: forecast_attributes(fulltime_roma: 1).except(:gold_points_stake),
        goals: { "0" => { scorer_value: scorer, assist_value: assist } }
      }
    end
end
