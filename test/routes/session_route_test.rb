# frozen_string_literal: true

require "test_helper"

class SessionRouteTest < RouteTest
  # status_303 answers 303 only on HTTP/1.1 and later; Rack::Test sends no protocol.
  BROWSER = SAME_ORIGIN.merge("SERVER_PROTOCOL" => "HTTP/1.1").freeze

  def setup
    @user = users(:operator)
    travel_to Time.utc(2026, 12, 4, 15, 0, 10)
  end

  test "password then totp signs in" do
    password_step

    assert_equal 303, last_response.status
    assert_equal "/session/totp", URI(last_response.location).path
    refute Session.sole.verified?
    get "/"
    assert_equal "/session/totp", URI(last_response.location).path, "an unverified session goes back to its code step"
    get "/session/new"
    assert_equal "/session/totp", URI(last_response.location).path

    post "/session/totp", {"code" => current_code}, BROWSER

    assert_equal 303, last_response.status
    assert_equal "/", URI(last_response.location).path
    assert Session.sole.verified?
    get "/"
    assert_equal 200, last_response.status
  end

  test "a wrong password gives 422 with the generic message" do
    [@user.email_address, "nobody@example.com"].each do |email_address|
      post "/session", {"email_address" => email_address, "password" => "not-the-password"}, BROWSER

      assert_equal 422, last_response.status
      assert_includes last_response.body, %(<p data-field-part="error" id="password-error">Correo o contraseña incorrectos.</p>)
      assert_match %r{id="password"[^>]*aria-invalid="true"}, last_response.body
    end
    refute Session.exists?
    assert_equal 1, @user.reload.failed_sign_in_attempts
  end

  test "a replayed totp code is refused" do
    code = current_code
    password_step
    post "/session/totp", {"code" => code}, BROWSER
    assert_equal "/", URI(last_response.location).path
    delete "/session", {}, BROWSER

    password_step
    post "/session/totp", {"code" => code}, BROWSER

    assert_equal 422, last_response.status
    assert_includes last_response.body, "Ese código no es válido. Usa el más reciente de tu app; si sigue fallando, revisa la hora de tu teléfono."
    refute Session.sole.verified?
  end

  test "a recovery code works once" do
    code = RecoveryCode.generate_for!(@user).first
    password_step
    post "/session/totp", {"recovery_code" => code.upcase}, BROWSER

    assert_equal "/", URI(last_response.location).path
    assert_equal({"remaining" => 9}, AuditEvent.find_by!(action: "two_factor.recovery_code_used").data)
    follow_redirect!
    assert_includes last_response.body, "Te quedan 9 códigos de recuperación.", "says how many are left"

    delete "/session", {}, BROWSER
    password_step
    post "/session/totp", {"recovery_code" => code}, BROWSER

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(<p data-field-part="error" id="recovery_code-error">Ese código no es válido o ya se usó.</p>)
  end

  test "the fifth failure records one sign_in.failures and ends the session" do
    password_step
    4.times do
      post "/session/totp", {"code" => "000000"}, BROWSER
      assert_equal 422, last_response.status
    end
    post "/session/totp", {"code" => "000000"}, BROWSER

    assert_equal "/session/new", URI(last_response.location).path
    refute Session.exists?
    assert_equal 1, AuditEvent.where(action: "sign_in.failures", subject_id: @user.id).count
    follow_redirect!
    assert_includes last_response.body, "Demasiados intentos. Vuelve a escribir tu contraseña."
  end

  test "ten wrong codes lock the code step, even for the right code, until it expires" do
    # From two addresses, as a distributed attacker would: totp/ip allows 5 codes a minute each.
    %w[203.0.113.1 203.0.113.2].each do |ip|
      password_step
      5.times { post "/session/totp", {"code" => "000000"}, BROWSER.merge("REMOTE_ADDR" => ip) }
    end
    assert_equal 1, AuditEvent.where(action: "sign_in.locked", subject_id: @user.id).count

    password_step
    post "/session/totp", {"code" => current_code}, BROWSER

    assert_equal 422, last_response.status
    assert_includes last_response.body, "Demasiados códigos incorrectos. Intenta de nuevo más tarde o usa un código de recuperación."
    refute Session.sole.verified?
    assert_equal 0, Session.sole.second_factor_attempts, "a refused attempt is not a failure"

    travel 16.minutes
    password_step
    post "/session/totp", {"code" => current_code}, BROWSER
    assert_equal "/", URI(last_response.location).path
    refute @user.reload.second_factor_locked?
  end

  test "a recovery code still signs in during a lock, and ends it" do
    code = RecoveryCode.generate_for!(@user).first
    @user.update_columns(second_factor_failures: 10, second_factor_locked_until: 1.hour.from_now)

    password_step
    post "/session/totp", {"recovery_code" => code}, BROWSER

    assert_equal "/", URI(last_response.location).path
    assert Session.sole.verified?
    refute @user.reload.second_factor_locked?
  end

  # The cookie's 30 days count from sign-in, not from the first cookie this browser got.
  test "an old browser cookie does not cut a new session short" do
    get "/session/new"
    travel 29.days
    password_step
    post "/session/totp", {"code" => current_code}, BROWSER
    travel 2.days

    get "/"
    assert_equal 200, last_response.status
  end

  test "sign out ends this session and sign out everywhere ends them all" do
    other = Session.start!(user: users(:viewer), ip: nil, user_agent: nil, verified: true).first
    Session.start!(user: @user, ip: nil, user_agent: nil, verified: true)
    sign_in_as @user
    post "/session", {"_method" => "delete"}, BROWSER

    assert_equal "/session/new", URI(last_response.location).path
    assert_equal 1, @user.sessions.count
    follow_redirect!
    assert_includes last_response.body, "Cerraste sesión."

    sign_in_as @user
    delete "/sessions", {}, BROWSER

    assert_equal "/session/new", URI(last_response.location).path
    refute @user.sessions.exists?
    assert Session.exists?(other.id)
  end

  private

  def password_step
    post "/session", {"email_address" => @user.email_address, "password" => PASSWORD}, BROWSER
  end

  def current_code = ROTP::TOTP.new(@user.totp_secret).now
end
