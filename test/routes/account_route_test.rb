# frozen_string_literal: true

require "test_helper"

class AccountRouteTest < RouteTest
  NEW_PASSWORD = "a-brand-new-password"
  CHANGE = {"_method" => "patch", "current_password" => PASSWORD, "password" => NEW_PASSWORD, "password_confirmation" => NEW_PASSWORD}.freeze

  test "the account page in es and en, for every role" do
    sign_in_as users(:viewer)
    get "/account"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "<h1>Your account</h1>"
    assert_includes last_response.body, "victor@example.com"
    assert_includes last_response.body, "Europe/Madrid"
    assert_includes last_response.body, "Other browsers signed in as you will be signed out."
    assert_includes last_response.body, %(<a data-account-part="link" href="/account" aria-current="page">Your account</a>)

    users(:viewer).update_column(:locale, "es")
    get "/account"
    assert_includes last_response.body, "<h1>Tu cuenta</h1>"
    assert_includes last_response.body, "Cambiar contraseña"
    assert_equal 1, last_response.body.scan(%(data-variant="primary")).size
  end

  test "you change your own language and time zone; the next page uses them" do
    olga = users(:operator)
    sign_in_as olga
    post "/account/preferences", {"_method" => "patch", "locale" => "en", "time_zone" => "Europe/Madrid"}, SAME_ORIGIN

    assert_equal "/account", URI(last_response.location).path
    olga.reload
    assert_equal ["en", "Europe/Madrid"], [olga.locale, olga.time_zone]
    follow_redirect!
    assert_includes last_response.body, "Saved your language and time zone."
    assert_includes last_response.body, %(<option value="Europe/Madrid" selected>)
  end

  test "an unknown time zone is a 422 with the error inline and changes nothing" do
    olga = users(:operator)
    sign_in_as olga
    post "/account/preferences", {"_method" => "patch", "locale" => "es", "time_zone" => "Mars/Olympus"}, SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="account-time-zone-error")
    assert_equal "America/Mexico_City", olga.reload.time_zone
  end

  test "changing preferences needs the CSRF token or a same-origin fetch" do
    sign_in_as users(:operator)
    post "/account/preferences", {"_method" => "patch", "locale" => "en", "time_zone" => "UTC"}

    assert_equal 403, last_response.status
    assert_equal "es", users(:operator).reload.locale
  end

  test "signed out, /account goes to sign-in" do
    get "/account"
    assert_equal AuthHelper::SIGN_IN_PATH, URI(last_response.location).path
  end

  test "a wrong current password is a 422 that says to retype all three, without a failed sign-in" do
    sign_in_as users(:operator)
    post "/account/password", CHANGE.merge("current_password" => "not-my-password", "password_confirmation" => "does-not-match-at-all"), SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, "No es tu contraseña actual."
    assert_includes last_response.body, %(id="account-password-confirmation-error")
    assert_includes last_response.body, "las tres contraseñas se borraron"
    assert_equal 0, users(:operator).reload.failed_sign_in_attempts
    assert users(:operator).authenticate_password(PASSWORD)
  end

  test "the account lists this person's browsers and signs out the others, one or all" do
    olga = users(:operator)
    sign_in_as olga
    firefox, = Session.start!(user: olga, ip: "198.51.100.20", user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) Gecko/20100101 Firefox/133.0", verified: true)
    Session.start!(user: olga, ip: "198.51.100.21", user_agent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0) AppleWebKit/605.1.15 Version/18.0 Mobile Safari/604.1", verified: true)
    Session.start!(user: olga, ip: "198.51.100.22", user_agent: "x", verified: false)
    Session.start!(user: users(:viewer), ip: "198.51.100.23", user_agent: "Edg/1", verified: true)

    get "/account"
    assert_includes last_response.body, "Firefox · macOS"
    assert_includes last_response.body, "Safari · iPhone"
    assert_includes last_response.body, "Este navegador"
    refute_includes last_response.body, "198.51.100.22", "a sign-in still at the code step isn't listed"
    refute_includes last_response.body, "198.51.100.23", "another person's sessions aren't listed"

    post "/account/sessions/#{firefox.id}", {"_method" => "delete"}, SAME_ORIGIN
    assert last_response.redirect?
    refute Session.exists?(firefox.id)

    post "/account/sessions", {"_method" => "delete"}, SAME_ORIGIN
    follow_redirect!
    assert_equal 200, last_response.status, "this browser stays signed in"
    assert_includes last_response.body, "Cerraste 1 sesión más.", "the sign-in at the code step is ended but not counted"
    assert_equal 1, olga.sessions.count
    assert_equal 1, users(:viewer).sessions.count
  end

  test "a session of someone else can't be ended from your account" do
    victor, = Session.start!(user: users(:viewer), ip: "198.51.100.30", user_agent: "x", verified: true)
    sign_in_as users(:operator)

    post "/account/sessions/#{victor.id}", {"_method" => "delete"}, SAME_ORIGIN
    assert last_response.redirect?
    assert Session.exists?(victor.id)
    follow_redirect!
    refute_includes last_response.body, "Cerraste la sesión en ese navegador."
  end

  test "an expired session isn't listed" do
    olga = users(:operator)
    sign_in_as olga
    old, = Session.start!(user: olga, ip: "198.51.100.40", user_agent: "x", verified: true)
    old.update_columns(created_at: 31.days.ago, last_seen_at: 31.days.ago)
    get "/account"
    refute_includes last_response.body, "198.51.100.40"
  end

  test "recovery codes made before a key rotation are flagged until new ones are generated" do
    olga = users(:operator)
    sign_in_as olga
    RecoveryCode.generate_for!(olga)
    olga.recovery_codes.update_all(created_at: 2.days.ago)
    get "/account"
    refute_includes last_response.body, %(id="recovery-codes-outdated")

    AuditEvent.record!(actor: nil, action: "key.rotated", subject: nil, data: {count: 3})
    {"es" => "Tus códigos de recuperación dejaron de funcionar cuando cambió la llave de cifrado",
     "en" => "Your recovery codes stopped working when the instance&#39;s encryption key changed"}.each do |locale, text|
      olga.update_column(:locale, locale)
      get "/account"
      assert_includes last_response.body, text
      refute_match(/recovery codes? left|códigos? de recuperación de 10|código de recuperación de 10/, last_response.body, "the count of void codes isn't shown")
    end

    RecoveryCode.generate_for!(olga)
    get "/account"
    refute_includes last_response.body, %(id="recovery-codes-outdated")
  end

  test "new recovery codes need the current password and show once" do
    olga = users(:operator)
    sign_in_as olga
    old = olga.recovery_codes.pluck(:code_digest)
    olga.recovery_codes.update_all(used_at: Time.current)
    get "/account"
    assert_includes last_response.body, "No te quedan códigos de recuperación"

    post "/account/recovery_codes", {"current_password" => "not-my-password"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="recovery-codes-dialog")
    assert_includes last_response.body, %(open data-dialog-open="modal")
    assert_includes last_response.body, %(id="recovery-current-password-error")
    assert_equal old.sort, olga.recovery_codes.reload.pluck(:code_digest).sort

    post "/account/recovery_codes", {"current_password" => PASSWORD, "code" => "000000"}, SAME_ORIGIN
    assert_equal 422, last_response.status, "the password alone isn't enough"
    assert_includes last_response.body, %(id="recovery-code-error")
    assert_equal old.sort, olga.recovery_codes.reload.pluck(:code_digest).sort

    olga.update_column(:totp_last_used_step, nil)
    post "/account/recovery_codes", {"current_password" => PASSWORD, "code" => ROTP::TOTP.new(olga.totp_secret).now}, SAME_ORIGIN
    assert_equal "/two_factor/recovery_codes", URI(last_response.location).path
    follow_redirect!
    assert_equal 10, last_response.body.scan(/<li>[a-z2-7]{5}-[a-z2-7]{5}<\/li>/).size
    assert_includes last_response.body, %(href="/account"), "Listo goes back to the account"
    assert_equal 10, olga.recovery_codes.reload.unused.count
    assert_empty old & olga.recovery_codes.pluck(:code_digest)
    assert AuditEvent.exists?(action: "two_factor.recovery_codes_regenerated", actor: olga)
  end

  test "the fifth wrong current password signs this session out" do
    sign_in_as users(:operator)
    4.times { post "/account/password", CHANGE.merge("current_password" => "not-my-password"), SAME_ORIGIN }
    assert_equal 422, last_response.status

    post "/account/password", CHANGE.merge("current_password" => "not-my-password"), SAME_ORIGIN
    assert last_response.redirect?
    assert_equal "/session/new", URI(last_response.location).path
    follow_redirect!
    assert_includes last_response.body, "Cerramos la sesión tras 5 contraseñas actuales incorrectas."
    get "/account"
    assert last_response.redirect?, "the session is gone"
    assert_equal 0, users(:operator).reload.sessions.count
  end

  test "a short new password is a 422 with the error inline" do
    sign_in_as users(:operator)
    post "/account/password", CHANGE.merge("password" => "short", "password_confirmation" => "short"), SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(<p data-field-part="error" id="account-password-error">Usa al menos 12 caracteres.</p>)
    assert_equal 0, users(:operator).reload.failed_sign_in_attempts
  end

  test "a change keeps this browser signed in, ends the others and is audited" do
    olga = users(:operator)
    other, = Session.start!(user: olga, ip: "203.0.113.9", user_agent: "other", verified: true)
    sign_in_as olga
    post "/account/password", CHANGE, SAME_ORIGIN

    assert_equal "/account", URI(last_response.location).path
    follow_redirect!
    assert_equal 200, last_response.status
    assert_includes last_response.body, "Cambiaste tu contraseña."
    refute Session.exists?(other.id)
    assert_equal 1, olga.sessions.count
    assert olga.reload.authenticate_password(NEW_PASSWORD)
    assert_equal [olga.id, nil], AuditEvent.where(action: "password.changed").last.then { [it.actor_id, it.subject_id] }
  end
end
