require "test_helper"
require_relative "../support/domain_test_helper"

class PilotSeasonTest < ActiveSupport::TestCase
  include DomainTestHelper

  test "twelve participants play eleven rounds with a late result, two corrections and season awards" do
    setup_domain
    europe = Competition.create!(name: "Pilot Europe")
    AchievementCatalog.install!(admin: @admin, european_competition_ids: [ europe.id ])
    participants = [ @user, @other_user ] + 10.times.map do |i|
      User.create!(nickname: "Pilot#{i}", email_address: "pilot#{i}@example.org",
                   password: "password", password_confirmation: "password")
    end
    participants.each { |user| fund(user: user, amount: 20) }
    games = [ @match ] + (2..11).map { |number| make_match(number: number) }
    choice = games.first.create_temporary_question!(text: "Будет ничья?", question_type: :choice, points: 5)
    yes = choice.options.create!(text: "Да", correct: true)
    choice.options.create!(text: "Нет")
    question = games.second.create_temporary_question!(text: "Кто хозяева?", question_type: :text, points: 7)
    question.accepted_answers.create!(answer_text: "Roma")

    games.each_with_index do |match, index|
      participants.each do |user|
        forecast = user.forecasts.new(match: match, **forecast_attributes(gold_points_stake: 1))
        forecast.temporary_question_option = yes if index.zero?
        forecast.temporary_answer_text = " roma " if index == 1
        assert ForecastSubmissionService.new(forecast: forecast).call, forecast.errors.full_messages.inspect
      end
      assert_equal 2, @user.reserved_gold_points(@season) if index == 1
    end

    games.each do |match|
      match.update!(kickoff_at: 1.day.ago)
      draft_result(match: match)
    end
    games[4].update!(status: :postponed)
    games.values_at(0, 1, 2, 3, 5).each { |match| confirm_game(match) }
    games[4].update!(status: :scheduled)
    confirm_game(games[4])
    games.drop(6).each { |match| confirm_game(match) }

    assert_equal 132, ForecastScore.count
    assert_equal 12, games[9].reload.standing_snapshot.entries.overall.count
    # Exact 0:0 gives 18 base + 1 stake. Top ten also count both question bonuses.
    baseline = standings(games.last)
    assert_equal [ 202 ] * 10, baseline.select { |entry| entry[2] == "top_ten" }.map(&:last)
    assert_equal [ 57 ] * 2, baseline.select { |entry| entry[2] == "challenger" }.map(&:last)
    balances = participants.map { |user| user.gold_points_balance(@season) }
    awards = UserAchievement.order(:id).pluck(:user_id, :achievement_id)
    2.times do
      rollback = MatchRollbackService.new(season: @season, keep_through_number: 9, admin: @admin)
      rollback.confirm!(token: rollback.token, reason: "Проверка пересчёта", confirmation: "1")
      assert_equal [ 2 ] * 12, participants.map { |user| user.reserved_gold_points(@season) }
      games.last(2).each { |match| confirm_game(match) }
      assert_equal baseline, standings(games.last)
      assert_equal balances, participants.map { |user| user.gold_points_balance(@season) }
      assert_equal awards, UserAchievement.order(:id).pluck(:user_id, :achievement_id)
    end

    completion = SeasonCompletionService.new(season: @season, admin: @admin)
    completion.complete!(token: completion.token, confirmation: "1")
    assert @season.reload.completed?
    assert_equal 12, UserAchievement.joins(:achievement).where(achievements: { rule_key: "optimist" }).count
    assert_equal 1, UserAchievement.joins(:achievement).where(achievements: { rule_key: "season_champion" }).count
    assert_equal [ 0 ] * 12, participants.map { |user| user.reserved_gold_points(@season) }
  end

  private
    def confirm_game(match)
      MatchConfirmationService.new(match_result: match.reload.match_result, admin: @admin).confirm!
    end

    def standings(match)
      match.reload.standing_snapshot.entries.order(:user_id).pluck(:user_id, :rank, :group_name, :points)
    end
end
