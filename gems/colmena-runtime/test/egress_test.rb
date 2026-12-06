# frozen_string_literal: true

require "test_helper"

class EgressTest < Minitest::Test
  include ColmenaRuntimeTest

  def setup
    @dir = Dir.mktmpdir("colmena-egress")
    @requests = Thread::Queue.new
    @web = TCPServer.new("127.0.0.1", 0)
    @threads = [Thread.new { serve_web }, Thread.new { serve_broker }]
  end

  def teardown
    @threads.each(&:kill)
    @web.close
    @broker&.close
    FileUtils.rm_rf(@dir)
  end

  def test_net_http_goes_through_the_broker
    out, err, status = fetch("http://127.0.0.1:#{@web.addr[1]}/hello")

    assert status.success?, err
    assert_equal "hello", out
    assert_equal "CONNECT 127.0.0.1:#{@web.addr[1]} HTTP/1.1", @requests.pop(timeout: 5)
  end

  def test_refused_connect_raises_econnrefused
    out, _err, _status = fetch("http://refused.example:443/")

    assert_match(/\AErrno::ECONNREFUSED .*egress refused refused\.example:443 \(403\)/, out)
  end

  private

  def broker_path = File.join(@dir, "egress.sock")

  def fetch(url)
    script = <<~RUBY
      require "net/http"
      begin
        print Net::HTTP.get(URI(#{url.dump}))
      rescue => e
        print "\#{e.class} \#{e.message}"
      end
    RUBY
    Open3.capture3({"COLMENA_EGRESS" => broker_path}, RbConfig.ruby, "-I#{ROOT}/lib", "-rcolmena/egress", "-e", script)
  end

  def splice(from, to)
    IO.copy_stream(from, to)
  rescue IOError, SystemCallError
    nil
  ensure
    to.close
  end

  def serve_web
    loop do
      client = @web.accept
      nil until client.gets == "\r\n"
      client.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello")
      client.close
    end
  end

  # A CONNECT broker like the host's: 403 for refused.example, else a spliced TCP tunnel.
  def serve_broker
    @broker = UNIXServer.new(broker_path)
    loop do
      client = @broker.accept
      request = client.gets.chomp
      nil until client.gets == "\r\n"
      @requests << request
      host, port = request.split[1].split(":")
      if host == "refused.example"
        client.write("HTTP/1.1 403 Forbidden\r\n\r\n")
        client.close
        next
      end
      upstream = TCPSocket.new(host, port.to_i)
      client.write("HTTP/1.1 200 Connection established\r\n\r\n")
      @threads << Thread.new { splice(client, upstream) }
      @threads << Thread.new { splice(upstream, client) }
    end
  end
end
