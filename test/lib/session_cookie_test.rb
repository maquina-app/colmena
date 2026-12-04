# frozen_string_literal: true

require "test_helper"

class SessionCookieTest < ColmenaTest
  include Rack::Test::Methods

  EMAIL = "maria.lopez@example.com"
  SECRET = "a1" * 64

  # A bare Roda app with Colmena's real session options, so the cookie can be read back.
  def app
    options = Colmena::SessionCookie.options("RACK_ENV" => "production", "COLMENA_SESSION_SECRET" => SECRET)
    Class.new(Roda) do
      plugin :sessions, **options
      route do |r|
        r.get("write") { session["email"] = EMAIL and "ok" }
        r.get("read") { session["email"].to_s }
      end
    end.freeze.app
  end

  test "the secret is 64 bytes derived from COLMENA_SESSION_SECRET" do
    secret = Colmena::SessionCookie.secret(SECRET)

    assert_equal 64, secret.bytesize
    assert_equal secret, Colmena::SessionCookie.secret(SECRET)
    refute_equal secret, Colmena::SessionCookie.secret("b2" * 64)
    refute_includes SECRET, secret[0, 32]
  end

  test "in production the cookie is __Host-, Secure, HttpOnly and SameSite=Lax" do
    get "https://colmena.test/write"
    cookie = last_response.headers["set-cookie"]

    assert_match(/\A__Host-colmena=/, cookie)
    assert_match(/; secure/i, cookie)
    assert_match(/; httponly/i, cookie)
    assert_match(/; samesite=lax/i, cookie)
    assert_match(%r{; path=/(;|\z)}i, cookie)
    refute_match(/; domain=/i, cookie)
  end

  test "the cookie value is encrypted and reads back on the server" do
    get "https://colmena.test/write"
    value = Rack::Utils.unescape(last_response.headers["set-cookie"][/\A[^=]+=([^;]+)/, 1])
    decoded = value.tr("-_", "+/").unpack1("m") # Roda writes urlsafe base64

    refute_includes value, EMAIL
    refute_includes decoded, EMAIL
    refute_includes decoded, "email"

    get "https://colmena.test/read"
    assert_equal EMAIL, last_response.body
  end

  # Roda's default would drop it after 7 idle days, before a member's 14-day session ends.
  test "the cookie survives two idle weeks and ends after 30 days" do
    get "https://colmena.test/write"
    travel 13.days
    get "https://colmena.test/read"
    assert_equal EMAIL, last_response.body

    travel 18.days
    get "https://colmena.test/read"
    assert_equal "", last_response.body
  end

  test "outside production the cookie works over plain http" do
    options = Colmena::SessionCookie.options("RACK_ENV" => "development", "COLMENA_SESSION_SECRET" => SECRET)

    assert_equal "_colmena", options[:key]
    refute options[:cookie_options][:secure]
  end
end
