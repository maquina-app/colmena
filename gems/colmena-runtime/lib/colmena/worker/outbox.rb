# frozen_string_literal: true

require "json"

module Colmena
  module Worker
    # Where every worker → host line goes: the current host connection, one JSON object per line,
    # written whole under a lock (runs write from their own threads). A line that would pass the
    # host's 1 MiB cap is shrunk first; with no host connected, lines are dropped.
    class Outbox
      MAX_LINE = 1024**2
      SHRUNK_CONTENT = 10_000

      def initialize
        @io = nil
        @lock = Mutex.new
      end

      def attach(io) = @lock.synchronize { @io = io }

      def detach(io) = @lock.synchronize { @io = nil if @io.equal?(io) }

      def write(message)
        line = encode(message)
        @lock.synchronize { @io&.write(line) }
      rescue IOError, SystemCallError
        nil
      end

      private

      def encode(message)
        line = "#{JSON.generate(message)}\n"
        line = "#{JSON.generate(shrink(message))}\n" if line.bytesize > MAX_LINE
        line
      rescue JSON::GeneratorError
        "#{JSON.generate(type: "error", run_id: message[:run_id], message: "#{message[:type]} could not be encoded")}\n"
      end

      def shrink(message)
        case message[:type]
        when "message" then message.merge(content: message[:content].to_s[0, SHRUNK_CONTENT])
        when "result" then message.merge(result: nil, error: message[:error] || "result_too_large")
        when "event" then message.merge(payload: {truncated: true})
        else {type: "error", run_id: message[:run_id], message: "#{message[:type]} is over 1 MiB"}
        end
      end
    end
  end
end
