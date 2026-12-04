# frozen_string_literal: true

require "test_helper"
require "stringio"

class HostAuthorizationTest < RouteTest
  def setup
    @io = StringIO.new
  end

  def app
    log = Colmena::Log.new(@io)
    Rack::Builder.new do
      use Colmena::RequestLog, log: log
      run App.app
    end
  end

  test "the configured host is served, with or without a port" do
    sign_in_as users(:owner)
    get "http://example.org/"
    assert_equal 200, last_response.status

    get "http://example.org:4015/"
    assert_equal 200, last_response.status
  end

  test "any other host is refused and logged" do
    get "http://attacker.test/", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}

    assert_equal 403, last_response.status
    assert_empty last_response.body
    assert_includes @io.string, "event=host.refused host=attacker.test path=/"
  end

  test "health checks and static assets answer whatever the host" do
    get "http://10.0.0.7/up"
    assert_equal 200, last_response.status

    get "http://10.0.0.7/assets/images/logo.svg" # committed: public/assets/ is built, not in git
    assert_equal 200, last_response.status
  end
end
