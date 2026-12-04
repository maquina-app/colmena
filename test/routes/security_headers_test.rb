# frozen_string_literal: true

require "test_helper"
require "digest"

class SecurityHeadersTest < RouteTest
  EXPECTED = %w[content-security-policy x-content-type-options x-frame-options referrer-policy
    cross-origin-opener-policy cross-origin-resource-policy permissions-policy].freeze

  test "every inline script on the page is allowed by hash, and nothing else inline is" do
    sign_in_as users(:owner)
    get "/"
    inline = last_response.body.scan(%r{<script[^>]*>(.+?)</script>}m).flatten
    script_src = last_response.headers["content-security-policy"][/script-src ([^;]+)/, 1].split

    assert_equal 2, inline.size
    inline.each { |script| assert_includes script_src, "'sha256-#{Digest::SHA256.base64digest(script)}'" }
    assert_equal ["'self'"], script_src.grep_v(/\A'sha256-/)
    refute_includes script_src, "'unsafe-inline'"
  end

  test "the policy forbids framing, plugins, base rewrites and foreign form targets" do
    get "/"
    csp = last_response.headers["content-security-policy"]

    ["default-src 'self'", "object-src 'none'", "base-uri 'none'", "form-action 'self'", "frame-ancestors 'none'"]
      .each { |directive| assert_includes csp, directive }
    assert_equal "nosniff", last_response.headers["x-content-type-options"]
    assert_equal "DENY", last_response.headers["x-frame-options"]
    assert_equal "same-origin", last_response.headers["referrer-policy"]
  end

  test "responses built outside Roda's response object get the headers too" do
    sign_in_as users(:owner)
    get "/"
    script = last_response.body[%r{"(/assets/js/application-\h{8}\.js)"}, 1]
    responses = {"asset" => -> { get script }, "csrf 403" => -> { post "/" }, "not found" => -> { get "/nowhere" }}

    responses.each do |name, request|
      request.call
      EXPECTED.each { |header| assert last_response.headers[header], "#{name} lacks #{header}" }
    end
  end

  test "HSTS and upgrade-insecure-requests only in production" do
    get "/"
    refute last_response.headers["strict-transport-security"]
    refute_includes last_response.headers["content-security-policy"], "upgrade-insecure-requests"

    app = Colmena::SecurityHeaders.new(->(_env) { [200, {}, []] }, production: true)
    _, headers, _ = app.call({})
    assert_equal "max-age=63072000; includeSubDomains", headers["strict-transport-security"]
    assert_includes headers["content-security-policy"], "upgrade-insecure-requests"
  end

  test "a header the app set is kept" do
    app = Colmena::SecurityHeaders.new(->(_env) { [200, {"x-frame-options" => "SAMEORIGIN"}, []] })
    _, headers, _ = app.call({})

    assert_equal "SAMEORIGIN", headers["x-frame-options"]
  end
end
