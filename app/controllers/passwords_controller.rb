class PasswordsController < ApplicationController
  allow_unauthenticated_access
  before_action :set_user_by_token, only: %i[edit update]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> {
    redirect_to new_password_path, alert: "Слишком много запросов. Попробуйте через несколько минут."
  }

  def new
  end

  def create
    email = params[:email_address].to_s.strip.downcase
    user = User.find_by(email_address: email) if email.present?
    if user && !user.legacy_account?
      PasswordsMailer.reset(user, user.recovery_state).deliver_later
    end

    redirect_to new_session_path, notice: "Если этот email привязан к аккаунту, на него придёт ссылка для смены пароля. Проверьте также папку «Спам»."
  end

  def edit
  end

  def update
    changed = User.transaction do
      # Take the SQLite write lock before rechecking a potentially reused link.
      User.where(id: @user.id).update_all("id = id")
      next false unless User.uncached { set_user_by_token }

      password = params[:password]
      confirmation = params[:password_confirmation]
      if !password.is_a?(String) || password.blank? || password.length < 8 || password.bytesize > 72
        @error = "Пароль должен содержать минимум 8 символов и занимать не больше 72 байт."
      elsif password != confirmation
        @error = "Пароли не совпадают. Введите их ещё раз."
      elsif @user.update(password: password, password_confirmation: confirmation, must_change_password: false)
        @user.sessions.destroy_all
        next true
      else
        @error = "Не удалось изменить пароль. Обратитесь к администратору."
      end
      false
    end
    return if performed?

    if changed
      redirect_to new_session_path, notice: "Пароль изменён. Войдите с новым паролем.", status: :see_other
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private
    def set_user_by_token
      # Keep the reset token out of Referer without turning the form's Origin into "null".
      response.headers["Referrer-Policy"] = "strict-origin"
      @user = User.find_by_password_reset_token(params[:token])
      return true if @user && !@user.legacy_account? && @user.email_address.present?

      redirect_to new_password_path, alert: "Ссылка недействительна или устарела. Запросите новую.", status: :see_other
      false
    end
end
