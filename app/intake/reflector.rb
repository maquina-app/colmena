# frozen_string_literal: true

require "async"
require "json"
require "socket"

module Intake
  # Asks a worker started in reflect mode what the package's code does: one NDJSON request
  # ({"type":"reflect"}) over its unix socket, one reply line within the timeout. The reply is the
  # reflection payload ({"agents": [{tools, mcp, fetch_allow, ...}]}).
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
