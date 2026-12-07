# frozen_string_literal: true

module Colmena
  # Access tokens for the OAuth MCP servers, asked of the host when a request needs one: the host
  # keeps the refresh tokens and the worker never stores a token beyond the scrub list. A request
  # is a `token` line through the outbox; the host's `token` reply, matched by request_id, comes
  # back through Worker::Service#handle into #deliver.
  module Host
    TIMEOUT = 15
    # Tokens handed out, newest last, kept only to scrub them from error text.
    SCRUBBED = 100

    @pending = {}
    @tokens = []
    @lock = Mutex.new

    class << self
      # Where `token` lines go: the configured service's outbox (nil until configure).
      attr_accessor :outbox

      # The access token for MCP server `name`, or McpUnavailable when the host has none for it
      # (its reply says why) or doesn't answer within `timeout` seconds.
      def token(name, timeout: TIMEOUT)
        id = SecureRandom.hex(16)
        queue = Thread::Queue.new
        @lock.synchronize { @pending[id] = queue }
        outbox&.write(type: "token", request_id: id, server: name)
        reply = queue.pop(timeout:) or raise McpUnavailable, "mcp #{name}: sign-in unavailable"

        access_token = reply["access_token"]
        unless access_token.is_a?(String) && !access_token.empty?
          # The host's error names the server already ("mcp linear: sign-in expired").
          error = reply["error"].is_a?(String) ? reply["error"][0, 200] : ""
          raise McpUnavailable, error.empty? ? "mcp #{name}: sign-in unavailable" : error
        end

        @lock.synchronize { @tokens = (@tokens - [access_token]).push(access_token).last(SCRUBBED) }
        access_token
      ensure
        @lock.synchronize { @pending.delete(id) }
      end

      # A host `token` reply, to the request waiting on its request_id; any other is dropped.
      def deliver(reply)
        queue = @lock.synchronize { @pending[reply["request_id"]] }
        queue&.push(reply)
      end

      def tokens = @lock.synchronize { @tokens.dup }
    end
  end
end
