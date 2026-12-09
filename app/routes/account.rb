# frozen_string_literal: true

# /account: who you are, your language and time zone, your password, the browsers signed in as
# you and your recovery codes (every role).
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
    unless changed
      sign_out_after_wrong_passwords
      next account_page(user:, status: 422)
    end

    flash["notice"] = t("account.password_changed")
    r.redirect "/account"
  end

  # POST /account/recovery_codes: new recovery codes behind the current password, shown once on
  # the enrolment's codes page (the old ones stop working).
  r.post "recovery_codes" do
    user = current_user
    codes = user.regenerate_recovery_codes!(current: r.POST["current_password"].to_s, code: r.POST["code"].to_s, keep: current_session)
    unless codes
      sign_out_after_wrong_passwords
      next account_page(user:, status: 422)
    end

    flash["recovery_codes"] = codes
    flash["recovery_codes_back"] = "/account"
    r.redirect "/two_factor/recovery_codes"
  end

  r.on "sessions" do
    others = current_user.sessions.where.not(id: current_session.id)

    # DELETE /account/sessions: signs out every other browser; this one stays. The notice counts
    # the ones the page listed, not sign-ins still at the code step (ended too).
    r.delete true do
      ended = others.signed_in.delete_all
      others.delete_all
      flash["notice"] = t("account.sessions.others_ended", count: ended)
      r.redirect "/account"
    end

    # DELETE /account/sessions/:id: signs out one other browser of yours (this one signs out from
    # the menu); an id that isn't one of them changes nothing and says nothing.
    r.delete Integer do |id|
      flash["notice"] = t("account.sessions.ended") if others.where(id:).delete_all == 1
      r.redirect "/account"
    end
  end
end

class App
  private

  # The fifth wrong current password in a session (Session::PASSWORD_CHANGE_TRIES) signs it out.
  def sign_out_after_wrong_passwords
    return unless current_session.password_change_tries_used_up?

    end_session!
    flash["notice"] = t("account.password_tries_used_up")
    request.redirect AuthHelper::SIGN_IN_PATH
  end

  # The account page, also re-rendered with 422 by a refused password, recovery-code or preferences
  # change (user carries its errors).
  def account_page(user: current_user, status: 200)
    response.status = status
    # Expired rows are deleted only when their token comes back, so they're left out here.
    sessions = user.sessions.signed_in.order(last_seen_at: :desc).reject(&:expired?)
    codes = {codes_left: user.recovery_codes.unused.count, codes_outdated_since: user.recovery_codes_outdated_since}
    view "account/show", locals: {user:, sessions:, current: current_session, **codes}
  end
end
