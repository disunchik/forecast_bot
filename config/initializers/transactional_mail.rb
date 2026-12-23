# Tests use Action Mailer's in-memory delivery. Local development can opt into SMTP.
unless Rails.env.test?
  if ENV["SMTP_ADDRESS"].present?
    settings = {
      address: ENV.fetch("SMTP_ADDRESS"),
      port: Integer(ENV.fetch("SMTP_PORT", "587")),
      domain: ENV.fetch("APP_HOST", "localhost"),
      user_name: ENV.fetch("SMTP_USERNAME"),
      password: ENV.fetch("SMTP_PASSWORD"),
      authentication: :plain,
      open_timeout: 5,
      read_timeout: 10,
      openssl_verify_mode: "peer"
    }
    if settings[:port] == 465
      settings[:ssl] = true
    else
      settings[:enable_starttls] = true
    end
    Rails.application.config.action_mailer.smtp_settings = settings
    Rails.application.config.action_mailer.delivery_method = :smtp
    Rails.application.config.action_mailer.raise_delivery_errors = true
  elsif Rails.env.development?
    Rails.application.config.action_mailer.delivery_method = :file
    Rails.application.config.action_mailer.file_settings = { location: Rails.root.join("tmp/mail") }
  end
end
