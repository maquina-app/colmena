# frozen_string_literal: true

require "socket"

module Colmena
  # Sends every TCP connection the process opens through the host's egress broker: an HTTP
  # CONNECT proxy on the unix socket named by COLMENA_EGRESS (the worker's sandbox has no network
  # of its own). Loads standalone (`ruby -r<gem>/lib/colmena/egress`), so bundler's own
  # `bundle install` goes through it too. Without COLMENA_EGRESS nothing changes.
  #
  # Handshake: `CONNECT host:port HTTP/1.1\r\nHost: host:port\r\n\r\n`, then the status line and
  # headers up to the blank line. 200 hands back the socket, which then carries the raw TCP
  # stream (TLS stays end to end); anything else raises Errno::ECONNREFUSED.
  module Egress
    MAX_HEADER = 8 * 1024

    class << self
      attr_reader :path

      def install(path)
        @path = path
        TCPSocket.singleton_class.prepend(TCPSocketOpen)
        Socket.singleton_class.prepend(SocketTcp)
      end

      # A unix socket to the broker, tunnelled to host:port.
      def connect(host, port)
        socket = UNIXSocket.new(path)
        name = host.to_s.delete_prefix("[").delete_suffix("]")
        target = name.include?(":") ? "[#{name}]:#{Integer(port)}" : "#{name}:#{Integer(port)}"
        socket.write("CONNECT #{target} HTTP/1.1\r\nHost: #{target}\r\n\r\n")
        status = read_head(socket)[/\AHTTP\/1\.[01] (\d{3})/, 1]
        raise Errno::ECONNREFUSED, "egress refused #{target} (#{status || "no answer"})" unless status == "200"

        socket.extend(TcpLike)
      rescue
        socket&.close
        raise
      end

      private

      # Reads byte by byte up to the blank line, so nothing of the tunnelled stream is consumed.
      def read_head(socket)
        head = +""
        until head.end_with?("\r\n\r\n")
          byte = socket.read(1) or break
          head << byte
          break if head.bytesize > MAX_HEADER
        end
        head
      end
    end

    # What net-http does to a TCP socket that a unix socket can't: TCP_NODELAY is a no-op.
    module TcpLike
      def setsockopt(level, *rest)
        return 0 if level == Socket::IPPROTO_TCP || level == :TCP

        super
      end
    end

    # TCPSocket.new/open (net-http, bundler's vendored Gem::Net::HTTP, Faraday's net_http adapter).
    module TCPSocketOpen
      def new(host, port, *_local, **_options) = Egress.connect(host, port)

      def open(host, port, *_local, **_options, &block)
        socket = Egress.connect(host, port)
        return socket unless block

        begin
          yield socket
        ensure
          socket.close
        end
      end
    end

    # Socket.tcp, for libraries that open connections through it.
    module SocketTcp
      def tcp(host, port, *_local, **_options, &block)
        socket = Egress.connect(host, port)
        return socket unless block

        begin
          yield socket
        ensure
          socket.close
        end
      end
    end
  end
end

Colmena::Egress.install(ENV["COLMENA_EGRESS"]) if ENV["COLMENA_EGRESS"].to_s != ""
