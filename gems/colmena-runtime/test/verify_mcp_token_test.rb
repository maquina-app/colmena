# frozen_string_literal: true

require "test_helper"

# Group 0 for the MCP OAuth token bridge (nexo_ai 0.17.0, ruby_llm 2.2.3): what a callable
# `token:` does at the wire, where an exception it raises surfaces, and how a stdio server that
# can't start fails. Recorded in the app's test/verify/VERIFICATION.md.
class VerifyMcpTokenTest < Minitest::Test
  URL = "https://linear.example.com/mcp"

  # A Streamable HTTP MCP server on the 2026-07-28 revision, offline: answers server/discover,
  # tools/list and tools/call, and records each request's method and Authorization header.
  def stub_server
    seen = []
    stub_request(:post, URL).to_return do |request|
      message = JSON.parse(request.body)
      seen << [message["method"], request.headers["Authorization"]]
      result = case message["method"]
      when "server/discover" then {"supportedVersions" => ["2026-07-28"], "capabilities" => {"tools" => {}}}
      when "tools/list" then {"tools" => [{"name" => "list_issues", "description" => "Lists issues.", "inputSchema" => {"type" => "object", "properties" => {}}}]}
      when "tools/call" then {"content" => [{"type" => "text", "text" => "3 open issues"}]}
      end
      {status: 200, headers: {"Content-Type" => "application/json"}, body: JSON.generate(jsonrpc: "2.0", id: message["id"], result:)}
    end
    seen
  end

  def build(token) = Nexo::MCP.build(name: :linear, transport: :http, url: URL, token:)

  def test_a_callable_token_is_read_again_for_every_request
    seen = stub_server
    calls = 0
    server = build(-> { "token-#{calls += 1}" })

    server.tools.first.call

    assert_equal [["server/discover", "Bearer token-1"], ["tools/list", "Bearer token-2"], ["tools/call", "Bearer token-3"]], seen
  end

  def test_a_raise_from_the_token_surfaces_unwrapped_at_listing_and_at_call
    stub_server
    failing = false
    server = build(-> { failing ? raise(Colmena::McpUnavailable, "mcp linear: sign-in expired") : "ok" })

    tool = server.tools.first
    failing = true
    error = assert_raises(Colmena::McpUnavailable) { tool.call }
    assert_equal "mcp linear: sign-in expired", error.message
    assert_nil error.cause, "ruby_llm's Outages re-raises an error that is not a RubyLLM::Error as it is"

    error = assert_raises(Colmena::McpUnavailable) { build(-> { raise Colmena::McpUnavailable, "mcp linear: sign-in expired" }).tools }
    assert_equal "mcp linear: sign-in expired", error.message
  end

  def test_a_stdio_server_whose_binary_is_missing_raises_enoent_at_listing
    server = Nexo::MCP.build(name: :files, transport: :stdio, command: ["/nonexistent/colmena-mcp-server"])

    error = assert_raises(Errno::ENOENT) { server.tools }
    assert_includes error.message, "/nonexistent/colmena-mcp-server"
  ensure
    server&.close
  end
end
