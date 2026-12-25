# frozen_string_literal: true

require "test_helper"

class RackAttackTest < RouteTest
  def setup
    Rack::Attack.reset!
  end

  def teardown
    Rack::Attack.reset!
  end

  test "blocks scanner paths" do
    %w[/wp-login.php /index.php /.env /.git/config].each do |path|
      get path

      assert_equal 403, last_response.status, path
    end
  end

  test "one email gets five sign-in attempts per three minutes, from any address" do
    5.times { |i| sign_in("Maria@Example.com", ip: "203.0.113.#{i}") }
    refute_equal 429, last_response.status

    sign_in(" maria@example.com ", ip: "203.0.113.99")
    assert_equal 429, last_response.status
    assert last_response.headers["retry-after"].to_i.positive?
    assert_equal "Retry later\n", last_response.body, "a client that doesn't ask for HTML keeps the plain answer"

    post "/session", {"email_address" => "maria@example.com"}, {"REMOTE_ADDR" => "203.0.113.98", "HTTP_SEC_FETCH_SITE" => "same-origin", "HTTP_ACCEPT" => "text/html,application/xhtml+xml"}
    assert_equal 429, last_response.status
    assert_equal "text/html; charset=utf-8", last_response.headers["content-type"]
    assert_includes last_response.body, "Demasiados intentos"
    assert_includes last_response.body, %(<h1>Demasiados intentos <span lang="en">· Too many attempts</span></h1>)
    assert_includes last_response.body, %(<script type="importmap" data-turbo-track="reload">), "Turbo shows the page only when its tracked head matches"
    assert last_response.headers["retry-after"].to_i.positive?
  end

  test "an email in the query string never signs in, so it can't step around the per-email limit" do
    email = users(:owner).email_address
    query = Rack::Utils.build_query("email_address" => email, "password" => ColmenaTest::PASSWORD)
    post "/session?#{query}", {}, {"REMOTE_ADDR" => "203.0.113.7", "HTTP_SEC_FETCH_SITE" => "same-origin"}

    assert_equal 422, last_response.status
  end

  test "one address gets ten sign-in attempts per three minutes, across emails" do
    10.times { |i| sign_in("user#{i}@example.com") }
    refute_equal 429, last_response.status

    sign_in("user10@example.com")
    assert_equal 429, last_response.status
  end

  test "other requests do not count against sign-in" do
    20.times { get "/" }
    sign_in("maria@example.com")

    refute_equal 429, last_response.status
  end

  test "the cache never holds the email in the clear" do
    sign_in("maria@example.com")
    keys = Rack::Attack.cache.store.instance_variable_get(:@data).keys

    assert keys.any? { it.include?("logins/email") }
    refute keys.any? { it.include?("maria") }
  end

  test "someone else's attempts don't lock out a browser that signed in before, which has its own limit" do
    owner = users(:owner)
    sign_in_as owner
    get "/" # the page after signing in sets it
    delete "/session", {}, SAME_ORIGIN
    known = rack_mock_session.cookie_jar[Colmena::KnownBrowser.cookie_name]
    clear_cookies
    Rack::Attack.reset!
    12.times { |i| sign_in(owner.email_address, ip: (i < 6) ? "203.0.113.#{i}" : "198.51.100.7") }
    assert_equal 429, last_response.status

    set_cookie "#{Colmena::KnownBrowser.cookie_name}=#{known}"
    post "/session", {"email_address" => owner.email_address, "password" => PASSWORD}, SAME_ORIGIN.merge("REMOTE_ADDR" => "198.51.100.7")
    assert_equal "/session/totp", URI(last_response.location).path, "from the attacker's own address too"

    4.times { sign_in(owner.email_address) }
    refute_equal 429, last_response.status
    sign_in(owner.email_address)
    assert_equal 429, last_response.status, "five for this browser"
  end

  test "a known browser is known for its own email only, and a made-up cookie for none" do
    sign_in_as users(:owner)
    get "/"
    delete "/session", {}, SAME_ORIGIN
    Rack::Attack.reset!
    6.times { |i| sign_in("maria@example.com", ip: "203.0.113.#{i}") }
    assert_equal 429, last_response.status

    clear_cookies
    set_cookie "#{Colmena::KnownBrowser.cookie_name}=#{"a" * 22}.#{"0" * 64}"
    6.times { |i| sign_in(users(:owner).email_address, ip: "203.0.113.#{i}") }
    assert_equal 429, last_response.status
  end

  test "one address gets five codes per minute" do
    5.times { post "/session/totp", {"code" => "000000"}, {"REMOTE_ADDR" => "198.51.100.7", "HTTP_SEC_FETCH_SITE" => "same-origin"} }
    refute_equal 429, last_response.status

    post "/two_factor", {"code" => "000000"}, {"REMOTE_ADDR" => "198.51.100.7", "HTTP_SEC_FETCH_SITE" => "same-origin"}
    assert_equal 429, last_response.status
  end

  # The sign-out form is a POST with _method=delete; MethodOverride runs before Rack::Attack.
  test "signing out does not count against sign-in" do
    11.times { post "/session", {"_method" => "delete"}, {"REMOTE_ADDR" => "198.51.100.7", "HTTP_SEC_FETCH_SITE" => "same-origin"} }
    assert_equal "/session/new", URI(last_response.location).path

    sign_in("maria@example.com")
    refute_equal 429, last_response.status
  end

  test "one address opens a reset link ten times an hour" do
    10.times { get "/password/reset/col_pwr_NotARealResetTokenAbcdefgh", {}, {"REMOTE_ADDR" => "198.51.100.7"} }
    assert_equal 404, last_response.status

    post "/password/reset/col_pwr_NotARealResetTokenAbcdefgh", {}, {"REMOTE_ADDR" => "198.51.100.7", "HTTP_SEC_FETCH_SITE" => "same-origin"}
    assert_equal 429, last_response.status
  end

  test "one email gets three forgot-password requests an hour, from any address" do
    3.times { |i| forgot("Maria@Example.com", ip: "203.0.113.#{i}") }
    refute_equal 429, last_response.status

    forgot(" maria@example.com ", ip: "203.0.113.99")
    assert_equal 429, last_response.status
    keys = Rack::Attack.cache.store.instance_variable_get(:@data).keys
    assert keys.any? { it.include?("password_forgot/email") }
    refute keys.any? { it.include?("maria") }
  end

  test "one address gets ten forgot-password requests an hour, across emails" do
    10.times { |i| forgot("user#{i}@example.com") }
    refute_equal 429, last_response.status

    forgot("user10@example.com")
    assert_equal 429, last_response.status
  end

  test "one address gets ten password changes per three minutes" do
    10.times { post "/account/password", {"_method" => "patch"}, {"REMOTE_ADDR" => "198.51.100.7", "HTTP_SEC_FETCH_SITE" => "same-origin"} }
    refute_equal 429, last_response.status

    post "/account/password", {"_method" => "patch"}, {"REMOTE_ADDR" => "198.51.100.7", "HTTP_SEC_FETCH_SITE" => "same-origin"}
    assert_equal 429, last_response.status
  end

  test "a peer outside COLMENA_TRUSTED_PROXIES can't name another client to step around a limit" do
    10.times do |i|
      sign_in("user#{i}@example.com", ip: "172.18.0.2", forged: {"HTTP_FORWARDED" => "for=198.51.100.#{i}", "HTTP_X_FORWARDED_FOR" => "203.0.113.#{i}"})
    end
    refute_equal 429, last_response.status

    sign_in("user10@example.com", ip: "172.18.0.2", forged: {"HTTP_FORWARDED" => "for=198.51.100.99", "HTTP_X_FORWARDED_FOR" => "203.0.113.99"})
    assert_equal 429, last_response.status
    keys = Rack::Attack.cache.store.instance_variable_get(:@data).keys
    assert keys.any? { it.include?("logins/ip:172.18.0.2") }
    refute keys.any? { it.match?(/198\.51\.100|203\.0\.113/) }
  end

  test "a trusted proxy's X-Forwarded-For names the client the throttle counts" do
    sign_in("maria@example.com", ip: "127.0.0.1", forged: {"HTTP_X_FORWARDED_FOR" => "203.0.113.50"})

    keys = Rack::Attack.cache.store.instance_variable_get(:@data).keys
    assert keys.any? { it.include?("logins/ip:203.0.113.50") }
  end

  private

  def forgot(email, ip: "198.51.100.7")
    post "/password/reset", {"email_address" => email}, {"REMOTE_ADDR" => ip, "HTTP_SEC_FETCH_SITE" => "same-origin"}
  end

  def sign_in(email, ip: "198.51.100.7", forged: {})
    post "/session", {"email_address" => email}, {"REMOTE_ADDR" => ip, "HTTP_SEC_FETCH_SITE" => "same-origin", **forged}
  end

  test "the 301st post to one webhook in a minute is throttled" do
    300.times { |i| post "/hooks/lin-0000000000", "{}", "REMOTE_ADDR" => "198.51.#{i / 100}.#{i % 100}" }
    refute_equal 429, last_response.status

    post "/hooks/lin-0000000000", "{}", "REMOTE_ADDR" => "198.51.100.200"
    assert_equal 429, last_response.status
    assert last_response.headers["retry-after"].to_i.positive?

    post "/hooks/brr-0000000000", "{}", "REMOTE_ADDR" => "198.51.100.201"
    assert_equal 404, last_response.status, "another slug has its own budget"
  end

  test "one address gets 60 downloads a minute, in the app and the API" do
    30.times { |i| get "/runs/#{i + 1}/outputs/report.html" }
    30.times { |i| get "/api/runs/#{i + 1}/outputs/report.html" }
    refute_equal 429, last_response.status

    get "/api/runs/1/outputs/report.html"
    assert_equal 429, last_response.status
    get "/runs/1/outputs"
    refute_equal 429, last_response.status, "the Outputs tab itself isn't a download"
    get "/api/runs/1"
    refute_equal 429, last_response.status, "polling a run's status isn't a download"
  end

  test "one address gets 120 webhook posts a minute across slugs" do
    120.times { |i| post "/hooks/s#{i}", "{}" }
    refute_equal 429, last_response.status
    post "/hooks/other", "{}"
    assert_equal 429, last_response.status
  end
end
