# frozen_string_literal: true

require "test_helper"

class TwoFactorRouteTest < RouteTest
  # status_303 answers 303 only on HTTP/1.1 and later; Rack::Test sends no protocol.
  BROWSER = SAME_ORIGIN.merge("SERVER_PROTOCOL" => "HTTP/1.1").freeze

  def setup
    @user = users(:viewer)
    @user.update_columns(totp_secret: nil, totp_enabled_at: nil)
    post "/session", {"email_address" => @user.email_address, "password" => PASSWORD}, BROWSER
  end

  test "enrollment shows the qr and keeps the secret" do
    assert_equal "/two_factor/new", URI(last_response.location).path

    get "/two_factor/new"

    assert_equal 200, last_response.status
    assert_match %r{<figure data-auth-part="qr"[^>]*>\s*<svg }, last_response.body
    refute_includes last_response.body, "<?xml"
    assert_includes last_response.body, %(<meta name="turbo-cache-control" content="no-cache">)
    secret = Session.sole.totp_secret
    assert_includes last_response.body, %(data-clipboard-text-value="#{secret}")
    assert_includes last_response.body, %(value="#{secret.scan(/.{4}/).join(" ")}"), "shown in groups of 4, copied whole"
    assert_nil @user.reload.totp_secret, "the user keeps a secret only once it is confirmed"

    get "/two_factor/new"
    assert_includes last_response.body, %(data-clipboard-text-value="#{secret}")
  end

  test "leaving enrollment halfway comes back to the same qr, not a new sign-in" do
    get "/two_factor/new"
    secret = Session.sole.totp_secret

    get "/"
    assert_equal "/two_factor/new", URI(last_response.location).path
    get "/session/new"
    assert_equal "/two_factor/new", URI(last_response.location).path
    follow_redirect!
    assert_includes last_response.body, %(data-clipboard-text-value="#{secret}")
    assert_includes last_response.body, "Entraste como #{@user.email_address}."
  end

  test "enrollment can be left: sign out goes back to the password step" do
    get "/two_factor/new"
    post "/session", {"_method" => "delete"}, BROWSER

    assert_equal "/session/new", URI(last_response.location).path
    refute Session.exists?
    get "/session/new"
    assert_equal 200, last_response.status
  end

  test "each browser enrolling gets its own secret, and the confirmed one is kept" do
    get "/two_factor/new"
    first = Session.sole
    other = Rack::Test::Session.new(Rack::MockSession.new(app))
    other.post "/session", {"email_address" => @user.email_address, "password" => PASSWORD}, BROWSER
    other.get "/two_factor/new"
    second = Session.where.not(id: first.id).sole

    refute_equal first.totp_secret, second.totp_secret
    refute_includes other.last_response.body, first.totp_secret

    post "/two_factor", {"code" => ROTP::TOTP.new(first.totp_secret).now}, BROWSER
    assert_equal first.totp_secret, @user.reload.totp_secret
  end

  test "confirming creates ten recovery codes and verifies the session" do
    get "/two_factor/new"
    post "/two_factor", {"code" => "000000"}, BROWSER
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Ese código no es válido. Usa el más reciente de tu app; si sigue fallando, revisa la hora de tu teléfono."

    post "/two_factor", {"code" => ROTP::TOTP.new(Session.sole.totp_secret).now}, BROWSER

    assert_equal 303, last_response.status
    assert_equal "/two_factor/recovery_codes", URI(last_response.location).path
    assert @user.reload.totp_enabled?
    assert_equal 10, @user.recovery_codes.count
    assert Session.sole.verified?

    follow_redirect!
    assert_equal 200, last_response.status
    assert_equal 10, last_response.body.scan(%r{<li>[a-z2-7]{5}-[a-z2-7]{5}</li>}).size
    assert_includes last_response.body, %(<meta name="turbo-cache-control" content="no-cache">)
    refute_includes last_response.body, "data:text/plain", "no data: URL to land in the download history"
    file = CGI.unescapeHTML(last_response.body[/data-recovery-codes-file-value="([^"]+)"/, 1])
    assert_includes file, @user.email_address
    assert_equal 10, file.scan(/^[a-z2-7]{5}-[a-z2-7]{5}$/).size, "the download carries the same codes"

    get "/two_factor/recovery_codes"
    assert_equal "/", URI(last_response.location).path, "the codes are shown once"
  end

  test "a lock refuses enrollment without pointing to recovery codes it doesn't have yet" do
    @user.update_columns(second_factor_locked_until: 1.hour.from_now)
    get "/two_factor/new"

    post "/two_factor", {"code" => ROTP::TOTP.new(Session.sole.totp_secret).now}, BROWSER

    assert_equal 422, last_response.status
    assert_includes last_response.body, "Demasiados códigos incorrectos. Intenta de nuevo más tarde."
    refute_includes last_response.body, "código de recuperación"
    refute @user.reload.totp_enabled?
  end

  # Until the code is confirmed the person is signed out, so the page follows the browser.
  test "renders in es and en" do
    {"es" => "Configura tu app de autenticación", "en" => "Set up your authenticator app"}.each do |locale, title|
      get "/two_factor/new", {}, {"HTTP_ACCEPT_LANGUAGE" => locale}

      assert_includes last_response.body, %(<html lang="#{locale}")
      assert_includes last_response.body, title
    end
  end
end
