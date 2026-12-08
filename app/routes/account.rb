# frozen_string_literal: true

# /account: who you are, and changing your password (every role).
App.hash_branch("account") do |r|
  authorize! :read

  # GET /account
  r.get true do
    account_page
  end

  # PATCH /account/password: keeps this browser signed in and ends every other session.
  r.patch "password" do
    user = current_user
    changed = user.change_password!(current: r.params["current_password"].to_s, password: r.params["password"].to_s,
      password_confirmation: r.params["password_confirmation"].to_s, keep: current_session)
    next account_page(user:, status: 422) unless changed

    flash["notice"] = t("account.password_changed")
    r.redirect "/account"
  end
end

class App
  private

  # The account page, also re-rendered with 422 by a refused password change (user carries its errors).
  def account_page(user: current_user, status: 200)
    response.status = status
    view "account/show", locals: {user:}
  end
end
