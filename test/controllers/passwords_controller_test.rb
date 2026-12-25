require "test_helper"

class PasswordsControllerTest < ActionDispatch::IntegrationTest
  setup { @user = users(:one) }

  test "login links to recovery and a normalized address receives a working link in both formats" do
    get new_session_path
    assert_select "a[href=?]", new_password_path, text: "Забыли пароль?"
    get new_password_path
    assert_select "input[type=email][required]"
    assert_emails 1 do
      post passwords_path, params: { email_address: " #{@user.email_address.upcase} " }
    end
    assert_redirected_to new_session_path
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ @user.email_address ], mail.to
    url = mail.text_part.decoded[%r{http://example.com/passwords/\S+/edit}]
    assert url
    assert_includes mail.html_part.decoded, url
    get url
    assert_response :success
    assert_equal "strict-origin", response.headers["Referrer-Policy"]
    assert_select "input[type=password]", count: 2
  end

  test "unknown and blank addresses give the same response without sending mail" do
    post passwords_path, params: { email_address: @user.email_address }
    notice = flash[:notice]
    assert notice.present?
    assert_no_enqueued_emails do
      [ "missing-user@example.com", "", nil ].each do |address|
        post passwords_path, params: { email_address: address }
        assert_redirected_to new_session_path
        assert_equal notice, flash[:notice]
      end
    end
  end

  test "expired and invalid links cannot open or change a password" do
    token = @user.password_reset_token
    travel 16.minutes do
      [ token, "invalid" ].each do |value|
        get edit_password_path(value)
        assert_redirected_to new_password_path
        change_password(value)
        assert_redirected_to new_password_path
      end
      assert @user.reload.authenticate("password")
    end
  end

  test "changing email invalidates a link and prevents delayed mail going to the new address" do
    token = @user.password_reset_token
    post passwords_path, params: { email_address: @user.email_address }
    assert_enqueued_emails 1
    @user.update!(email_address: "new@example.org")
    perform_enqueued_jobs
    assert_empty ActionMailer::Base.deliveries
    change_password(token)
    assert_redirected_to new_password_path
    assert @user.reload.authenticate("password")
  end

  test "reset ends all sessions and the link cannot be reused" do
    2.times { @user.sessions.create! }
    token = @user.password_reset_token
    change_password(token)
    assert_redirected_to new_session_path
    assert @user.reload.authenticate("newpassword")
    assert_empty @user.sessions
    change_password(token, "changedagain")
    assert_redirected_to new_password_path
    assert @user.reload.authenticate("newpassword")
  end

  test "invalid submissions preserve sessions and allow retry on the same form" do
    session = @user.sessions.create!
    token = @user.password_reset_token
    [ [ "", "" ], [ "short", "short" ], [ "я" * 37, "я" * 37 ], [ "longpassword", "different" ] ].each do |password, confirmation|
      put password_path(token), params: { password: password, password_confirmation: confirmation }
      assert_response :unprocessable_entity
      assert_equal "strict-origin", response.headers["Referrer-Policy"]
      assert_select "[role=alert][autofocus]"
      assert Session.exists?(session.id)
      assert @user.reload.authenticate("password")
    end
    change_password(token)
    assert_redirected_to new_session_path
  end

  private
    def change_password(token, password = "newpassword")
      put password_path(token), params: { password: password, password_confirmation: password }
    end
end
