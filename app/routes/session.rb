# frozen_string_literal: true

# Sign-in in two steps, then sign-out.
#   GET  /session/new    password step          POST /session        password → unverified session
#   GET  /session/totp   code step (?recovery=1) POST /session/totp   code or recovery code → verified session
#   DELETE /session      sign out (also from an unverified session)
App.hash_branch(:public, "session") do |r|
  # A half-finished sign-in goes on where it stopped: signing in again would start a new session,
  # and with it a new enrollment QR that a phone which already scanned the old one can't match.
  r.get "new" do
    r.redirect "/" if signed_in?
    path = unfinished_sign_in_path and r.redirect(path)

    view "session/new", locals: {email_address: ""}, layout: "layouts/auth"
  end

  # Same answer for an unknown email and a wrong password; only known users count failures.
  # The body only, never the query string: the per-email throttle (LOGIN_EMAIL) reads the body.
  r.post true do
    email_address = r.POST["email_address"].to_s.strip
    user = User.authenticate_by(email_address:, password: r.POST["password"].to_s, deactivated_at: nil)

    if user
      start_session!(user, verified: false)
      r.redirect(user.totp_enabled? ? "/session/totp" : "/two_factor/new")
    end

    User.active.find_by(email_address:)&.register_failed_sign_in!
    response.status = 422
    view "session/new", locals: {email_address:, error: t("session.new.invalid")}, layout: "layouts/auth"
  end

  r.delete true do
    end_session!
    flash["notice"] = t("session.signed_out")
    r.redirect AuthHelper::SIGN_IN_PATH
  end

  r.is "totp" do
    pending = pending_session
    r.redirect "/" if pending&.verified?
    r.redirect AuthHelper::SIGN_IN_PATH unless pending&.user&.totp_enabled?
    user = pending.user

    r.get do
      view "session/totp", locals: {recovery: r.params["recovery"] == "1"}, layout: "layouts/auth"
    end

    r.post do
      # A lock refuses app codes only: a recovery code (50 random bits) can't be guessed, so it
      # always lets the real person back in, and its success ends the lock.
      recovery = r.POST.key?("recovery_code")
      if !recovery && user.second_factor_locked?
        response.status = 422
        next view("session/totp", locals: {recovery:, error: t("session.totp.locked")}, layout: "layouts/auth")
      end

      left = recovery ? user.use_recovery_code!(r.POST["recovery_code"]) : user.verify_totp(r.POST["code"])
      if left
        user.reset_failed_sign_ins!
        start_session!(user, verified: true)
        # The home page renders in the user's language, not this unverified page's (the browser's).
        flash["notice"] = I18n.with_locale(user.locale) { t("session.recovery.left", count: left) } if recovery
        r.redirect "/"
      end

      fail_second_factor!(pending)

      response.status = 422
      error = t(recovery ? "session.recovery.invalid" : "session.totp.invalid")
      view "session/totp", locals: {recovery:, error:}, layout: "layouts/auth"
    end
  end
end

# DELETE /sessions: sign out everywhere (every session of the signed-in user).
App.hash_branch("sessions") do |r|
  r.delete true do
    current_user.sessions.delete_all
    end_session!
    flash["notice"] = t("session.signed_out")
    r.redirect AuthHelper::SIGN_IN_PATH
  end
end
