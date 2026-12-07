# frozen_string_literal: true

require "async"
require "json"
require "socket"

module Intake
  # Asks a worker started in reflect mode what the package's code does: one NDJSON request
  # ({"type":"reflect"}) over its unix socket, one reply line within the timeout. The reply is the
  # reflection payload ({"agents": [{tools, mcp, fetch_allow, ...}]}); an `error` reply raises with
  # the worker's message (already scrubbed of credentials and PII by the worker).
  class Reflector
    TIMEOUT = 30
    MAX_LINE = 1024**2

    class Error < StandardError; end

    def initialize(socket_path:, timeout: TIMEOUT)
      @socket_path = socket_path
      @timeout = timeout
    end

    def call(_version)
      Sync do |task|
        task.with_timeout(@timeout) do
          UNIXSocket.open(@socket_path) do |socket|
            socket.write(%({"type":"reflect"}\n))
            reply = JSON.parse(socket.gets("\n", MAX_LINE).to_s)
            raise Error, reply["message"].to_s[0, 300] if reply.is_a?(Hash) && reply["type"] == "error"
            raise Error, "the reflection is not an object with agents" unless reply.is_a?(Hash) && reply["agents"].is_a?(Array)

            reply.except("type")
          end
        end
      end
    rescue JSON::ParserError
      raise Error, "the reflection is not JSON"
    end
  end
end
