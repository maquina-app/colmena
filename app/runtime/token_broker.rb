# frozen_string_literal: true

require "async"
require "async/semaphore"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "../../lib/colmena/oauth"

module Runtime
  # Answers workers' `token` requests ({"type" => "token", "request_id", "server"}) with an
  # access token for an OAuth MCP server bound to their version (McpConnection.token_for). One
  # Async::Semaphore per connection, process-wide, so requests that find the same token about to
  # expire refresh it once: the others wait, then read the refreshed one. The refresh token and
  # the client secret never leave this process; only the access token crosses the worker socket.
  #
  # Each worker gets at most RATE answers per WINDOW seconds, across its runs: package code can
  # send token lines itself, and a request names no run (the worker can't be trusted to say
  # which), so the cap is per package version. Past it the worker gets an error answer.
  class TokenBroker
    REQUEST_ID = /\A[0-9a-f]{8,64}\z/
    SERVER = /\A[a-z0-9][a-z0-9_-]{0,62}\z/
    RATE = 120
    WINDOW = 60

    def self.default = @default ||= new

    def initialize(transport: Colmena::OAuth::Transport.new, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new,
      clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @transport = transport
      @broadcaster = broadcaster
      @log = log
      @clock = clock
      @semaphores = Hash.new { |hash, id| hash[id] = Async::Semaphore.new(1) }
      @answered = Hash.new { |hash, id| hash[id] = [] }
    end

    # Runs the block alone for connection_id. Answers the block's value.
    def synchronize(connection_id, &) = @semaphores[connection_id].acquire(&)

    # The reply line for a worker of version_id, or nil for a request that names no request id.
    def answer(message, version_id:)
      request_id = message["request_id"]
      server = message["server"].to_s
      return unless request_id.is_a?(String) && request_id.match?(REQUEST_ID)

      reply = if throttled?(version_id)
        {"error" => "mcp #{server[0, 63]}: too many token requests"}
      elsif server.match?(SERVER)
        McpConnection.token_for(version_id:, server:, lock: method(:synchronize), transport: @transport, broadcaster: @broadcaster)
      else
        {"error" => "mcp server: not bound"}
      end
      {"type" => "token", "request_id" => request_id, **reply}
    rescue => error
      @log.error("mcp.token_failed", package_version_id: version_id, error_class: error.class.name)
      {"type" => "token", "request_id" => request_id, "error" => "mcp #{server}: sign-in unavailable"}
    end

    private

    # True once version_id had RATE answers in the last WINDOW seconds; otherwise counts this one.
    def throttled?(version_id)
      now = @clock.call
      times = @answered[version_id]
      times.shift while times.any? && times.first <= now - WINDOW
      return true if times.size >= RATE

      times << now
      false
    end
  end
end
