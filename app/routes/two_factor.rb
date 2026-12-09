# frozen_string_literal: true

require "rqrcode"

# TOTP enrollment, required for everyone before their first verified session.
#   GET  /two_factor/new             QR + key + code boxes (unverified session, TOTP not on yet)
#   POST /two_factor                 a valid code turns TOTP on and verifies the session
#   GET  /two_factor/recovery_codes  the 10 codes, once, from the flash
App.hash_branch(:public, "two_factor") do |r|
  r.get "recovery_codes" do
    codes = flash["recovery_codes"]
    r.redirect "/" unless signed_in? && codes.is_a?(Array) && codes.any?

    back = (flash["recovery_codes_back"] == "/account") ? "/account" : "/"
    view "two_factor/recovery_codes", locals: {codes:, back:}, layout: "layouts/auth", layout_opts: {locals: {no_cache: true}}
  end

  pending = pending_session
  r.redirect "/" if pending&.verified?
  r.redirect AuthHelper::SIGN_IN_PATH unless pending
  user = pending.user
  r.redirect "/session/totp" if user.totp_enabled?

  secret = pending.enrollment_secret!

  # Black on white in every theme so phones can scan it; the XML prolog has no place inside HTML.
  enrollment = lambda do |error: nil|
    qr = RQRCode::QRCode.new(user.totp_provisioning_uri(secret))
      .as_svg(use_path: true, viewbox: true, standalone: true, color: "000", fill: "fff")
      .sub(/\A<\?xml[^>]*\?>/, "")
    view "two_factor/new", locals: {qr:, secret:, error:}, layout: "layouts/auth",
      layout_opts: {locals: {no_cache: true}}
  end

  r.get("new") { enrollment.call }

  r.post true do
    if user.second_factor_locked?
      response.status = 422
      next enrollment.call(error: t("two_factor.new.locked"))
    end

    codes = user.enable_two_factor!(r.params["code"], secret:)
    if codes
      user.reset_failed_sign_ins!
      start_session!(user, verified: true)
      flash["recovery_codes"] = codes
      r.redirect "/two_factor/recovery_codes"
    end

    fail_second_factor!(pending)

    response.status = 422
    enrollment.call(error: t("two_factor.new.invalid"))
  end
end
