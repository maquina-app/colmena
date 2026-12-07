# frozen_string_literal: true

require "async"
require "socket"
require "uri"
require_relative "../../lib/colmena/log"
require_relative "../../lib/colmena/public_address"

module Workers
  # The only way out of a worker's sandbox (which has no network of its own): an HTTP CONNECT
  # broker on a unix socket in the worker's socket directory. Each connection asks
  # `CONNECT host:port`; a pair in `allow` gets a TCP connection spliced through (TLS stays end
  # to end), anything else a 403. The worker gem's colmena/egress routes every TCP connect here
  # (COLMENA_EGRESS). Hosts come from the version: its provider's base URL, its MCP servers and
  # capabilities.fetch (ports 443 and 80); bundle install gets the lockfile's gem sources. Those
  # come from a package or the team, so the name is resolved here and every address must be
  # public (Colmena::PublicAddress; the connection goes to the checked address, so DNS can't
  # change in between), trying IPv4 addresses first: a host without IPv6 can't reach an AAAA
  # answer. `trusted` entries (the provider's base URL, which an operator typed and which may be a
  # local model server) skip that check.
  class Egress
    REQUEST_LINE = %r{\ACONNECT ([A-Za-z0-9.-]{1,253}|\[[0-9A-Fa-f:.]+\]):(\d{1,5}) HTTP/1\.[01]\r?\n\z}
    MAX_HEADER_LINES = 32
    CONNECT_TIMEOUT = 10
    CHUNK = 16 * 1024

    # "host:port" entries for a URL, a bare host (443 and 80) or a "host:port".
    def self.entries(target)
      target = target.to_s.strip.downcase
      return [] if target.empty?

      if target.include?("://")
        uri = URI.parse(target)
        uri.host ? ["#{uri.host}:#{uri.port}"] : []
      elsif target.match?(/:\d+\z/)
        [target]
      else
        ["#{target}:443", "#{target}:80"]
      end
    rescue URI::InvalidURIError
      []
    end

    attr_reader :path

    def initialize(path, allow:, trusted: [], log: Colmena::Log.new, connect_timeout: CONNECT_TIMEOUT, resolver: Addrinfo, connector: Socket)
      @path = path.to_s
      @trusted = trusted.flat_map { self.class.entries(it) }.to_set
      @allow = allow.flat_map { self.class.entries(it) }.to_set | @trusted
      @resolver = resolver
      @connector = connector
      @log = log
      @connect_timeout = connect_timeout
    end

    def allowed?(host, port) = @allow.include?(entry(host, port)) || @allow.include?("#{host.downcase}:#{port}")

    # Listens until the task is cancelled; each connection is a child task.
    def run(task)
      File.delete(@path) if File.socket?(@path)
      File.umask(0o007).then { |previous| @server = UNIXServer.new(@path).tap { File.umask(previous) } }
      loop do
        client = @server.accept
        task.async { serve(client) }
      end
    ensure
      close
    end

    def close
      @server&.close
      @server = nil
      File.delete(@path) if File.socket?(@path)
    rescue SystemCallError, IOError
      nil
    end

    private

    def serve(client)
      host, port = request(client)
      return refuse(client, "400 Bad Request") unless host
      return refuse(client, "403 Forbidden", host:) unless allowed?(host, port)

      addresses = destinations(host, port)
      return refuse(client, "403 Forbidden", host:) if addresses.empty?

      upstream = Async::Task.current.with_timeout(@connect_timeout) { connect(addresses, port) }
      client.write("HTTP/1.1 200 Connection Established\r\n\r\n")
      splice(client, upstream)
    rescue Async::TimeoutError, SystemCallError, SocketError
      refuse(client, "502 Bad Gateway", host:)
    ensure
      upstream&.close
      client.close unless client.closed?
    end

    def entry(host, port) = "#{bare(host)}:#{port}"

    def bare(host) = host.downcase.delete_prefix("[").delete_suffix("]")

    # Where to connect: a trusted host as named; any other only when every address it resolves
    # to is public, then those addresses, IPv4 first. [] when refused.
    def destinations(host, port)
      return [bare(host)] if @trusted.include?(entry(host, port)) || @trusted.include?("#{host.downcase}:#{port}")

      addresses = @resolver.getaddrinfo(bare(host), port, nil, :STREAM).map(&:ip_address).uniq
      return [] if addresses.empty? || addresses.any? { Colmena::PublicAddress.private?(it) }

      addresses.partition { !it.include?(":") }.flatten
    rescue SocketError
      []
    end

    # The first address that answers; the last one's error when none does.
    def connect(addresses, port)
      addresses.each_with_index do |address, index|
        return @connector.tcp(address, port)
      rescue SystemCallError, SocketError
        raise if index == addresses.size - 1
      end
    end

    # The CONNECT line and its headers (ignored), or nil when it isn't one.
    def request(client)
      line = client.gets("\n", 1024)
      match = line && REQUEST_LINE.match(line)
      return unless match

      MAX_HEADER_LINES.times do
        header = client.gets("\n", 8192)
        return if header.nil?
        break if header.strip.empty?
      end
      [match[1], match[2].to_i]
    end

    def refuse(client, status, host: nil)
      @log.info("egress.refused", status: status.to_i, host:) if host
      client.write("HTTP/1.1 #{status}\r\ncontent-length: 0\r\n\r\n")
    rescue SystemCallError, IOError
      nil
    end

    # Copies both ways until either side closes.
    def splice(client, upstream)
      Async do |task|
        up = task.async { copy(client, upstream) }
        copy(upstream, client)
        up.cancel
      end.wait
    end

    def copy(from, to)
      while (data = from.readpartial(CHUNK))
        to.write(data)
      end
    rescue SystemCallError, IOError
      nil
    ensure
      half_close(to)
    end

    def half_close(socket)
      socket.close_write unless socket.closed?
    rescue SystemCallError, IOError
      nil
    end
  end
end
