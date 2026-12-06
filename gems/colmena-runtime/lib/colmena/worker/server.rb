# frozen_string_literal: true

require "json"
require "socket"

module Colmena
  module Worker
    # Listens on the unix socket the host connects to and serves one connection at a time:
    # newline-delimited JSON, lines capped at 1 MiB. The socket is made 0770 through the umask
    # (path-based chmod fails inside Landlock), so the host reaches it through a shared group.
    class Server
      MAX_LINE = Outbox::MAX_LINE

      def initialize(path, service)
        @path = path
        @service = service
      end

      def run
        listen
        loop { serve(@server.accept) }
      ensure
        @server&.close
        File.unlink(@path) if @server && File.socket?(@path)
      end

      def listen
        File.unlink(@path) if File.exist?(@path) || File.symlink?(@path)
        previous = File.umask(0o007)
        @server = UNIXServer.new(@path)
      ensure
        File.umask(previous) if previous
      end

      def serve(io)
        outbox = @service.outbox
        outbox.attach(io)
        outbox.write(@service.ready) unless @service.reflecting?
        while (line = io.gets("\n", MAX_LINE))
          unless line.end_with?("\n")
            refuse(io) if line.bytesize >= MAX_LINE
            break
          end
          receive(line)
        end
      rescue IOError, SystemCallError
        nil
      ensure
        outbox.detach(io)
        io.close unless io.closed?
      end

      private

      # Answers the error, then drains what the host is still sending for a moment before closing:
      # closing a unix socket with unread input resets it, and the host would lose the error.
      def refuse(io)
        @service.error("line over 1 MiB")
        io.close_write
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1
        while (left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive? && io.wait_readable(left)
          break if io.read_nonblock(64 * 1024, exception: false).nil?
        end
      end

      def receive(line)
        message = JSON.parse(line)
        message.is_a?(Hash) ? @service.handle(message) : @service.error("a message must be a JSON object")
      rescue JSON::ParserError
        @service.error("a message must be JSON")
      end
    end
  end
end
