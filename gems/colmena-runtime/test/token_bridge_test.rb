# frozen_string_literal: true

require "test_helper"

# The worker half of the MCP OAuth bridge: an "auth" => "oauth" server's token comes from the
# host, asked for on a `token` line and answered by a `token` reply with the same request_id.
class TokenBridgeTest < Minitest::Test
  include ColmenaRuntimeTest

  URL = "https://linear.example.com/mcp"
  TOKEN = "lin_oauth_access_0042"
  LINEAR = {"transport" => "http", "url" => URL, "auth" => "oauth", "allow" => ["list_issues"]}.freeze

  # The host end of the worker's connection, offline: reads `token` lines and answers each with
  # the reply the block gives (nil: no answer), through the service's message handling.
  class FakeHost
    attr_reader :requests

    def initialize(service, &answer)
      @service = service
      @answer = answer
      @requests = []
    end

    def write(line)
      request = JSON.parse(line)
      return unless request["type"] == "token"

      @requests << request
      reply = @answer.call(request, @requests.size)
      @service.handle({"type" => "token", "request_id" => request["request_id"], **reply}) if reply
    end
  end

  def setup
    @service = ColmenaRuntimeTest.service
    @settings = Colmena::Runtime.settings
    Colmena::Runtime.settings = @settings.with(mcp: @settings.mcp.merge("linear" => LINEAR))
  end

  # Calls super: webmock/minitest resets its stubs and request log in Minitest::Test#teardown.
  def teardown
    Colmena::Runtime.settings = @settings
    @service.outbox.detach(@host) if @host
    super
  end

  def answer_with(&answer)
    @host = FakeHost.new(@service, &answer)
    @service.outbox.attach(@host)
    @host
  end

  def test_an_oauth_server_gets_a_token_from_the_host_on_each_read
    host = answer_with { |_, count| {"access_token" => "#{TOKEN}#{count}"} }

    settings = Colmena.mcp(:linear)

    assert_equal [:transport, :url, :token], settings.keys
    assert_equal [:http, URL], settings.values_at(:transport, :url)
    assert_equal ["#{TOKEN}1", "#{TOKEN}2"], 2.times.map { settings[:token].call }
    assert_equal [["token", "linear"]] * 2, host.requests.map { it.values_at("type", "server") }
    assert_equal "crm-token-123", Colmena.mcp(:crm)[:token], "a bearer server keeps its token"
  end

  def test_token_round_trip_through_the_socket_and_scrubbed_after
    worker, host = UNIXSocket.pair
    serving = Thread.new { Colmena::Worker::Server.new(nil, @service).serve(worker) }
    assert_equal "ready", JSON.parse(host.gets)["type"]

    asking = Thread.new { Colmena::Host.token("linear") }
    request = JSON.parse(host.gets)
    assert_equal ["type", "request_id", "server"], request.keys
    assert_equal "token", request["type"]
    assert_equal "linear", request["server"]
    assert_match(/\A\h{32}\z/, request["request_id"])

    host.write("#{JSON.generate(type: "token", request_id: "not-pending", access_token: "other-token")}\n")
    host.write("#{JSON.generate(type: "token", request_id: request["request_id"], access_token: TOKEN)}\n")
    host.write(%({"type":"ping"}\n))

    assert_equal TOKEN, asking.value
    assert_equal("pong", JSON.parse(host.gets)["type"], "an unknown request_id is dropped without an error")
    assert_includes Colmena::Worker::Configuration.credentials(Colmena::Runtime.settings), TOKEN
    assert_equal "RuntimeError: 401 for Bearer [secret]", @service.send(:describe, RuntimeError.new("401 for Bearer #{TOKEN}"))
  ensure
    host&.close
    serving&.join(5)
  end

  def test_an_error_reply_reaches_the_model_as_the_tool_error
    seen = stub_linear
    answer_with { |_, count| (count < 3) ? {"access_token" => TOKEN} : {"error" => "mcp linear: sign-in expired"} }
    server = Nexo::MCP.build(name: :linear, **Colmena.mcp(:linear))
    tool = Colmena::McpTool.new(server.tools.first, server: "linear")

    assert_equal({error: "mcp linear: sign-in expired"}, tool.call)
    assert_equal ["server/discover", "tools/list"], seen, "the call never reached the server"
  end

  def test_no_answer_in_time_is_unavailable
    host = answer_with { nil }

    error = assert_raises(Colmena::McpUnavailable) { Colmena::Host.token("linear", timeout: 0.05) }

    assert_equal "mcp linear: sign-in unavailable", error.message
    assert_nil Colmena::Host.deliver({"request_id" => host.requests.last["request_id"], "access_token" => TOKEN}), "the request is no longer pending"
  end

  def test_a_run_that_fails_for_want_of_a_sign_in_says_so
    lines = Lines.new
    outbox = Colmena::Worker::Outbox.new.tap { it.attach(lines) }
    wrapped = begin
      begin
        raise Colmena::McpUnavailable, "mcp linear: sign-in expired"
      rescue Colmena::McpUnavailable
        raise ArgumentError, "agent build failed"
      end
    rescue ArgumentError => e
      e
    end

    [Colmena::McpUnavailable.new("mcp linear: #{"x" * 300}"), wrapped, RuntimeError.new("ana@example.com")].each_with_index do |error, index|
      Colmena::Worker::Run.new("run_#{index}", outbox:).fail(error)
    end

    assert_equal ["mcp linear: #{"x" * 188}", "mcp linear: sign-in expired", "RuntimeError: <EMAIL_1>"], lines.all.map { it["error"] }
  end

  def test_a_stdio_server_that_cannot_start_fails_naming_it
    agent = Class.new(Nexo::Agent) { mcp :files, transport: :stdio, command: ["/nonexistent/colmena-mcp-server"] }

    error = assert_raises(Colmena::McpUnavailable) { agent.new.chat }

    assert_equal "mcp files: couldn't start", error.message
  end

  private

  def stub_linear
    seen = []
    stub_request(:post, URL).to_return do |request|
      message = JSON.parse(request.body)
      seen << message["method"]
      result = (message["method"] == "server/discover") ? {"supportedVersions" => ["2026-07-28"]} : {"tools" => [{"name" => "list_issues", "inputSchema" => {"type" => "object"}}]}
      {status: 200, headers: {"Content-Type" => "application/json"}, body: JSON.generate(jsonrpc: "2.0", id: message["id"], result:)}
    end
    seen
  end
end
