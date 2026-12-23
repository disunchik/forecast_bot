# Executed once by bin/demo after db:prepare. Never populate a regular development database.
db = Pathname.new(ActiveRecord::Base.connection_db_config.database).realpath
unless Rails.env.development? && db.dirname.parent == Rails.root.join("storage").realpath &&
       db.dirname.basename.to_s.match?(/\Ademo-[a-z0-9_-]{1,32}\z/) && db.basename.to_s == "development.sqlite3" &&
       db.dirname.join("secret").file? && !db.dirname.join("accounts.txt").exist?
  abort "Используйте bin/demo с новым именем."
end

accounts = []
ApplicationRecord.transaction do
  abort "Демобаза уже заполнена." if User.exists? || Match.exists? || Player.exists?
  season = Season.active.sole
  competition = Competition.find_by!(name: "Серия А")
  admin, user, rival = %w[DemoAdmin DemoFan DemoRival].map do |nickname|
    password = SecureRandom.hex(8)
    accounts << "#{nickname}  #{password}"
    User.create!(nickname: nickname, email_address: "#{nickname.downcase}@example.invalid",
                 password: password, password_confirmation: password, role: nickname == "DemoAdmin" ? :admin : :user)
  end
  GoldPointsService.manual!(user: user, season: season, amount: 10, note: "Старт демо", admin: admin)
  RomaRosterSource.catalog.fetch("players").each do |row|
    Player.create!(name: row.fetch("name"), roma_profile_key: row.fetch("key"))
  end

  derby = season.matches.create!(forecast_number: 1, competition: competition, opponent: "Лацио", kickoff_at: 6.hours.from_now)
  # Submit through the normal service inside the open window, then simulate the passage of time.
  [ user, rival ].each do |participant|
    forecast = participant.forecasts.new(match: derby, halftime_roma: 0, halftime_opponent: 0,
                                         fulltime_roma: participant == user ? 0 : 1, fulltime_opponent: 0,
                                         gold_points_stake: participant == user ? 2 : 0)
    raise ActiveRecord::RecordInvalid, forecast unless ForecastSubmissionService.new(forecast: forecast).call
  end
  derby.update!(kickoff_at: 1.day.ago)
  derby.create_match_result!(halftime_roma: 0, halftime_opponent: 0, fulltime_roma: 0, fulltime_opponent: 0)

  home = season.matches.create!(forecast_number: 2, competition: competition, opponent: "Интер", kickoff_at: 24.hours.from_now)
  question = home.create_temporary_question!(question_type: :choice, text: "Забьёт ли Рома в первом тайме?", points: 2)
  %w[Да Нет].each { |answer| question.options.create!(text: answer) }
  away = season.matches.create!(forecast_number: 3, competition: competition, opponent: "Милан", venue: :away, kickoff_at: 36.hours.from_now)
  away.create_temporary_question!(question_type: :text, text: "Сколько угловых подаст Рома?", points: 3)
end

File.open(db.dirname.join("accounts.txt"), "wx", 0o600) { |file| file.puts(accounts) }
