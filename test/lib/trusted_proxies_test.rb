# frozen_string_literal: true

require "test_helper"

class TrustedProxiesTest < ColmenaTest
  test "only the configured networks are trusted, and only X-Forwarded-For names the client" do
    assert_equal [:x_forwarded], Rack::Request.forwarded_priority
    assert_equal "172.18.0.2", ip("REMOTE_ADDR" => "172.18.0.2", "HTTP_FORWARDED" => "for=198.51.100.77")
    assert_equal "172.18.0.2", ip("REMOTE_ADDR" => "172.18.0.2", "HTTP_X_FORWARDED_FOR" => "198.51.100.77")
    assert_equal "10.0.0.5", ip("REMOTE_ADDR" => "10.0.0.5", "HTTP_X_FORWARDED_FOR" => "198.51.100.77")
    assert_equal "198.51.100.77", ip("REMOTE_ADDR" => "127.0.0.1", "HTTP_X_FORWARDED_FOR" => "198.51.100.77")
    assert_equal "127.0.0.1", ip("REMOTE_ADDR" => "127.0.0.1", "HTTP_FORWARDED" => "for=198.51.100.77"), "Forwarded: is never read"
  end

  test "a proxy network from COLMENA_TRUSTED_PROXIES; the client is the last untrusted hop" do
    filter = Colmena::TrustedProxies.filter(Colmena.trusted_proxies("COLMENA_TRUSTED_PROXIES" => " 172.18.0.0/16, fd00::/8 "))

    assert filter.call("172.18.0.2")
    assert filter.call("::ffff:172.18.0.2")
    assert filter.call("fd00::1")
    refute filter.call("127.0.0.1")
    refute filter.call("172.19.0.2")
    refute filter.call("not-an-address")
    refute filter.call("unix")
  end

  test "unset means loopback; a malformed entry refuses to boot" do
    filter = Colmena::TrustedProxies.filter(Colmena.trusted_proxies({}))
    assert filter.call("127.0.0.1")
    assert filter.call("::1")
    refute filter.call("192.168.1.1")

    env = ENV.to_h.merge("COLMENA_TRUSTED_PROXIES" => "172.18.0.0/16,kamal")
    error = assert_raises(Colmena::BootError) { Colmena.check_boot!(env:) }
    assert_includes error.message, "COLMENA_TRUSTED_PROXIES"
  end

  test "a forwarded request from a private peer the setting misses is noted, a public one is not" do
    filter = Colmena::TrustedProxies.filter(Colmena.trusted_proxies({}))
    observe = ->(env) { Colmena::TrustedProxies.observe(env, filter:, now: Time.at(0)) }

    observe.call("REMOTE_ADDR" => "172.19.0.2")
    observe.call("REMOTE_ADDR" => "198.51.100.7", "HTTP_X_FORWARDED_FOR" => "203.0.113.9")
    observe.call("REMOTE_ADDR" => "not-an-address", "HTTP_X_FORWARDED_FOR" => "203.0.113.9")
    assert_nil Colmena::TrustedProxies.untrusted, "no header, or a client sending it itself"
    assert_nil Colmena::TrustedProxies.forwarded_at

    observe.call("REMOTE_ADDR" => "127.0.0.1", "HTTP_X_FORWARDED_FOR" => "203.0.113.9")
    assert_equal Time.at(0), Colmena::TrustedProxies.forwarded_at

    observe.call("REMOTE_ADDR" => "::ffff:172.19.0.2", "HTTP_X_FORWARDED_FOR" => "203.0.113.9")
    assert_equal Colmena::TrustedProxies::Untrusted.new(peer: "::ffff:172.19.0.2", at: Time.at(0)), Colmena::TrustedProxies.untrusted
  ensure
    Colmena::TrustedProxies.forget!
  end

  private

  def ip(env) = Rack::Request.new(Rack::MockRequest.env_for("/", env)).ip
end
