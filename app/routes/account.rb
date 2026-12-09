# frozen_string_literal: true

# /account: who you are, your language and time zone, and changing your password (every role).
App.hash_branch("account") do |r|
  authorize! :read

  # GET /account
  r.get true do
    account_page
  end

  # PATCH /account/preferences: the language and time zone the app uses for you.
  r.patch "preferences" do
    user = current_user
    next account_page(user:, status: 422) unless user.update(locale: r.POST["locale"].to_s, time_zone: r.POST["time_zone"].to_s)

    flash["notice"] = I18n.with_locale(user.locale) { t("account.preferences_saved") }
    r.redirect "/account"
  end

  # PATCH /account/password: keeps this browser signed in and ends every other session. The fifth
  # wrong current password in this session signs it out instead.
  r.patch "password" do
    user = current_user
    changed = user.change_password!(current: r.params["current_password"].to_s, password: r.params["password"].to_s,
      password_confirmation: r.params["password_confirmation"].to_s, keep: current_session)
    if !changed && current_session.password_change_tries_used_up?
      end_session!
      flash["notice"] = t("account.password_tries_used_up")
      r.redirect AuthHelper::SIGN_IN_PATH
    end
    next account_page(user:, status: 422) unless changed

    flash["notice"] = t("account.password_changed")
    r.redirect "/account"
  end
end

class App
  private

  # The account page, also re-rendered with 422 by a refused password or preferences change (user
  # carries its errors).
  def account_page(user: current_user, status: 200)
    response.status = status
    view "account/show", locals: {user:}
  end
end
