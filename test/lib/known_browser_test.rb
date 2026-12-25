# frozen_string_literal: true

require "test_helper"

class KnownBrowserTest < ColmenaTest
  PRODUCTION = {"RACK_ENV" => "production", "COLMENA_SESSION_SECRET" => "a1" * 64}.freeze

  test "the cookie is known for its email, whatever its case, and for nothing else" do
    value = Colmena::KnownBrowser.cookie("maria@example.com", PRODUCTION)[:value]

    assert_equal value[0, 22], id(value, " Maria@Example.com ")
    assert_nil id(value, "ana@example.com")
    assert_nil id(value, "maria@example.com", PRODUCTION.merge("COLMENA_SESSION_SECRET" => "b2" * 64))
    assert_nil id("x#{value[1..]}", "maria@example.com") unless value.start_with?("x")
    assert_nil id(nil, "maria@example.com")
    refute_includes value, "maria"
  end

  test "in production it is __Host-, Secure, HttpOnly and SameSite=Lax" do
    cookie = Colmena::KnownBrowser.cookie("maria@example.com", PRODUCTION)

    assert_equal "__Host-colmena_known", Colmena::KnownBrowser.cookie_name(PRODUCTION)
    assert_equal [true, true, :lax, "/"], cookie.values_at(:secure, :httponly, :same_site, :path)
    refute cookie.key?(:domain)
  end

  private

  def id(value, email, env = PRODUCTION)
    headers = value ? {"HTTP_COOKIE" => "#{Colmena::KnownBrowser.cookie_name(env)}=#{value}"} : {}
    Colmena::KnownBrowser.id(Rack::Request.new(Rack::MockRequest.env_for("/", headers)), email, env)
  end
end
