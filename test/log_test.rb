# frozen_string_literal: true

require "test_helper"
require "stringio"

class LogTest < ColmenaTest
  EMAIL = "maria.lopez@example.com"
  CARD = "4111 1111 1111 1111"
  PHONE = "+52 55 1234 5678"
  API_KEY = "sk-live-9f8e7d6c5b4a39281706"
  CURP = "LOMA850101MDFPRR09"
  RFC = "LOMA850101AB1"
  PLANTED = [EMAIL, CARD, PHONE, API_KEY, CURP, RFC].freeze

  def setup
    @io = StringIO.new
    @log = Colmena::Log.new(@io)
  end

  test "keys outside the allowlist are filtered" do
    @log.info("run.started", run_id: 7, email: "anyone", prompt: "hello")

    assert_equal "at=info event=run.started run_id=7 email=[FILTERED] prompt=[FILTERED]\n", @io.string
  end

  test "allowlisted values are scrubbed of personal data and secrets" do
    PLANTED.each { |value| @log.info("probe", error_message: "got #{value} here") }

    PLANTED.each { |value| refute_includes @io.string, value }
    %w[[EMAIL] [NUMBER] [SECRET] [CURP] [RFC]].each { |label| assert_includes @io.string, label }
  end

  test "Colmena tokens are scrubbed at any length" do
    tokens = %w[col_inv_8kQx2ZrT9mWv4NbHc7LpYs3D col_pat_short col_ses_Ab12 cst_Zz9]
    tokens.each { |token| @log.info("probe", path: "/invitations/#{token}") }

    tokens.each { |token| refute_includes @io.string, token }
    assert_equal tokens.size, @io.string.scan("path=/invitations/[TOKEN]").size
  end

  test "ordinary values survive scrubbing" do
    @log.info("request", method: "GET", path: "/agents/12/runs", status: 200, duration_ms: 4)

    assert_equal "at=info event=request method=GET path=/agents/12/runs status=200 duration_ms=4\n", @io.string
  end

  test "exceptions keep their class and lose the data in their message" do
    @log.exception("request.failed", ArgumentError.new("bad input #{EMAIL} #{CARD}"))

    assert_includes @io.string, "error_class=ArgumentError"
    PLANTED.each { |value| refute_includes @io.string, value }
  end

  test "ActiveRecord does not log SQL or bind values" do
    assert_nil ActiveRecord::Base.logger
  end
end

class RequestLogTest < RouteTest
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

  test "a request logs its path without the query string" do
    sign_in_as users(:owner)
    @io.truncate(0)
    @io.rewind
    get "/", {email: LogTest::EMAIL, token: LogTest::API_KEY}

    assert_match %r{\Aat=info event=request method=GET path=/ status=200 duration_ms=\d+\n\z}, @io.string
  end

  test "a request body never reaches the log" do
    post "/", LogTest::PLANTED.each_with_index.to_h { |value, index| ["field#{index}", value] }

    refute_empty @io.string
    LogTest::PLANTED.each { |value| refute_includes @io.string, value }
  end

  test "health checks and assets are not logged" do
    get "/up"
    get "/assets/application.css"

    assert_empty @io.string
  end

  test "an unhandled error renders the error page and logs only its class" do
    # Rack quotes the offending parameter name in the error it raises for this body.
    post "/", "#{LogTest::EMAIL}[]=1&#{LogTest::EMAIL}[x]=2", {"HTTP_ACCEPT_LANGUAGE" => "en"}

    assert_equal 500, last_response.status
    assert_includes last_response.body, "Something went wrong on our side"
    assert_includes @io.string, "event=request.failed error_class=Rack::"
    refute_includes @io.string, LogTest::EMAIL
  end
end
