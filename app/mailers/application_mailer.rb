class ApplicationMailer < ActionMailer::Base
  default from: ENV.fetch("MAIL_FROM", "AS Roma <noreply@localhost>")
  layout "mailer"
end
