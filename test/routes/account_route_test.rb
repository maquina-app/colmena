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
