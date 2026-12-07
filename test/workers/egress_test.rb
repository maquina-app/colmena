# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class EgressTest < ColmenaTest
  def setup
    @dir = Dir.mktmpdir("eg")
    @log = StringIO.new
  end

  def teardown = FileUtils.remove_entry(@dir)

  test "entries from urls, bare hosts and host:port" do
    assert_equal ["api.openai.com:443"], Workers::Egress.entries("https://API.openai.com/v1")
    assert_equal ["mcp.example.com:8443"], Workers::Egress.entries("https://mcp.example.com:8443/sse")
    assert_equal ["docs.rutanorte.mx:443", "docs.rutanorte.mx:80"], Workers::Egress.entries("docs.rutanorte.mx")
    assert_equal ["index.rubygems.org:443"], Workers::Egress.entries("index.rubygems.org:443")
    assert_equal [], Workers::Egress.entries(" ")
  end

  test "an allowed host is spliced through, anything else refused" do
    upstream = TCPServer.new("127.0.0.1", 0)
    port = upstream.addr[1]
    echo = Thread.new do
      peer = upstream.accept
      peer.write(peer.gets.upcase)
      peer.close
    end
    # The package's host resolves to loopback: refused even though it is allowed by name.
    resolver = Struct.new(:address) { def getaddrinfo(*) = [Addrinfo.tcp(address, 443)] }.new("127.0.0.1")
    egress = Workers::Egress.new(File.join(@dir, "egress.sock"), allow: ["docs.example.com"], trusted: ["http://127.0.0.1:#{port}"],
      log: Colmena::Log.new(@log), resolver:)

    replies = Sync do |task|
      server = task.async { egress.run(it) }
      sleep 0.01 until File.socket?(egress.path)
      answers = [
        ask(egress.path, "CONNECT 127.0.0.1:#{port} HTTP/1.1\r\nHost: x\r\n\r\nhello\n", lines: 3),
        ask(egress.path, "CONNECT 127.0.0.1:#{port + 1} HTTP/1.1\r\n\r\n"),
        ask(egress.path, "CONNECT docs.example.com:443 HTTP/1.1\r\n\r\n"),
        ask(egress.path, "GET / HTTP/1.1\r\n\r\n")
      ]
      server.stop
      answers
    end
    echo.join(2)

    assert_equal "HTTP/1.1 200 Connection Established\r\n\r\nHELLO\n", replies[0]
    assert replies[1].start_with?("HTTP/1.1 403 Forbidden"), replies[1]
    assert replies[2].start_with?("HTTP/1.1 403 Forbidden"), "a private address behind an allowed name: #{replies[2]}"
    assert replies[3].start_with?("HTTP/1.1 400 Bad Request"), replies[3]
    assert_includes @log.string, "event=egress.refused status=403 host=127.0.0.1"
    assert_includes @log.string, "event=egress.refused status=403 host=docs.example.com"
    refute File.exist?(egress.path), "the socket is removed when the broker stops"
  ensure
    upstream&.close
  end

  test "tries every address of a public host, IPv4 first, until one answers" do
    upstream = TCPServer.new("127.0.0.1", 0)
    echo = Thread.new do
      peer = upstream.accept
      peer.write(peer.gets.upcase)
      peer.close
    end
    # rubygems.org answers AAAA first; on a host without IPv6 that address is unreachable.
    resolver = Struct.new(:addresses) { def getaddrinfo(*) = addresses.map { Addrinfo.tcp(it, 443) } }
      .new(["2606:4700::6810:1", "151.101.1.1", "151.101.65.1"])
    tried = []
    connector = Struct.new(:tried, :port) do
      def tcp(address, _port)
        tried << address
        raise Errno::EHOSTUNREACH if address.include?(":") || address == "151.101.1.1"

        TCPSocket.new("127.0.0.1", port)
      end
    end.new(tried, upstream.addr[1])
    egress = Workers::Egress.new(File.join(@dir, "egress.sock"), allow: ["rubygems.org"], log: Colmena::Log.new(@log), resolver:, connector:)

    reply = Sync do |task|
      server = task.async { egress.run(it) }
      sleep 0.01 until File.socket?(egress.path)
      ask(egress.path, "CONNECT rubygems.org:443 HTTP/1.1\r\n\r\nhello\n", lines: 3).tap { server.stop }
    end
    echo.join(2)

    assert_equal "HTTP/1.1 200 Connection Established\r\n\r\nHELLO\n", reply
    assert_equal ["151.101.1.1", "151.101.65.1"], tried
  ensure
    upstream&.close
  end

  private

  def ask(path, request, lines: nil)
    socket = UNIXSocket.new(path)
    socket.write(request)
    lines ? Array.new(lines) { socket.gets }.join : socket.read
  ensure
    socket&.close
  end
end
