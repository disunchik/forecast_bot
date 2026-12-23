class PasswordsMailer < ApplicationMailer
  def reset(user, requested_state)
    return if user.legacy_account? || user.email_address.blank? || user.recovery_state != requested_state

    @user = user
    @reset_url = edit_password_url(user.password_reset_token)
    mail subject: "Смена пароля — прогнозы AS Roma", to: user.email_address
  end
end
