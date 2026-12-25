# frozen_string_literal: true

require "test_helper"
require "stringio"

class RequestParamsTest < RouteTest
  BROKEN = {"bad escape" => "email_address=%zz", "not UTF-8" => "email_address=%FF%FE", "not UTF-8 in a name" => "%FF=1",
            "nested, not UTF-8" => "a[b][]=%FF", "clashing types" => "a=1&a[b]=2", "too deep" => "a#{"[b]" * 60}=1",
            "too many" => "a=1&" * 5000}.freeze

  test "a form that can't be read answers a plain 400" do
    BROKEN.each do |name, body|
      post "/session", body, SAME_ORIGIN

      assert_equal [400, "Bad request\n"], [last_response.status, last_response.body], name
      assert_equal "nosniff", last_response.headers["x-content-type-options"], name
    end
  end

  test "a query string that can't be read answers 400 on any verb" do
    %w[get post].product(BROKEN.values.first(6)).each do |verb, query|
      # Not Rack::Test's get: its URI parser refuses these before the app sees them.
      env = Rack::MockRequest.env_for("/session/new", SAME_ORIGIN.merge(:method => verb.upcase, "HTTP_HOST" => "example.org"))
      status, = app.call(env.merge("QUERY_STRING" => query))

      assert_equal 400, status, "#{verb} #{query}"
    end
  end

  test "accents and empty values pass" do
    get "/session/new?q=caf%C3%A9&empty=&flag"

    assert_equal 200, last_response.status
  end

  test "an exception in middleware is logged and never shown" do
    log = StringIO.new
    app = Colmena::RequestLog.new(->(_env) { raise ArgumentError, "maria@example.com" }, log: Colmena::Log.new(log))
    status, _, body = app.call(Rack::MockRequest.env_for("/session"))

    assert_equal [500, ["Internal server error\n"]], [status, body]
    assert_includes log.string, "error_class=ArgumentError"
    refute_includes log.string, "maria@example.com"
  end
end
