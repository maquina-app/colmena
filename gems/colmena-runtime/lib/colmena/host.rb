# frozen_string_literal: true

module Colmena
  # The worker's requests to the host: a line through the outbox with a fresh request_id, and the
  # host's reply of the same type and request_id, back through Worker::Service#handle into
  # #deliver. `token` asks for an OAuth MCP server's access token (the host keeps the refresh
  # tokens and the worker never stores a token beyond the scrub list); `memory` reaches the
  # agent's memory (Colmena::Memory); `output` saves a run's files (Colmena::Output).
  module Host
    TIMEOUT = 15
    # Tokens handed out, newest last, kept only to scrub them from error text.
    SCRUBBED = 100

    @pending = {}
    @tokens = []
    @lock = Mutex.new

    class << self
      # Where request lines go: the configured service's outbox (nil until configure).
      attr_accessor :outbox

      # Sends a `type` request with `fields` and waits up to `timeout` seconds for the host's
      # reply (a Hash), or nil when none came.
      def request(type, timeout: TIMEOUT, **fields)
        id = SecureRandom.hex(16)
        queue = Thread::Queue.new
        @lock.synchronize { @pending[id] = [type, queue] }
        outbox&.write(type:, request_id: id, **fields)
        queue.pop(timeout:)
      ensure
        @lock.synchronize { @pending.delete(id) }
      end

      # The access token for MCP server `name`, or McpUnavailable when the host has none for it
      # (its reply says why) or doesn't answer within `timeout` seconds.
      def token(name, timeout: TIMEOUT)
        reply = request("token", timeout:, server: name) or raise McpUnavailable, "mcp #{name}: sign-in unavailable"

        access_token = reply["access_token"]
        unless access_token.is_a?(String) && !access_token.empty?
          # The host's error names the server already ("mcp linear: sign-in expired").
          error = reply["error"].is_a?(String) ? reply["error"][0, 200] : ""
          raise McpUnavailable, error.empty? ? "mcp #{name}: sign-in unavailable" : error
        end

        @lock.synchronize { @tokens = (@tokens - [access_token]).push(access_token).last(SCRUBBED) }
        access_token
      end

      # A host reply, to the request of the same type waiting on its request_id; any other is dropped.
      def deliver(reply)
        type, queue = @lock.synchronize { @pending[reply["request_id"]] }
        queue&.push(reply) if type == reply["type"]
      end

      def tokens = @lock.synchronize { @tokens.dup }
    end
  end
end
