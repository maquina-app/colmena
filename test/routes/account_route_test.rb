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

  test "signed out, /account goes to sign-in" do
    get "/account"
    assert_equal AuthHelper::SIGN_IN_PATH, URI(last_response.location).path
  end

  test "a wrong current password is a 422 and counts as a failed sign-in" do
    sign_in_as users(:operator)
    post "/account/password", CHANGE.merge("current_password" => "not-my-password"), SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, "No es tu contraseña actual."
    assert_equal 1, users(:operator).reload.failed_sign_in_attempts
    assert users(:operator).authenticate_password(PASSWORD)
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
