# frozen_string_literal: true

require "socket"

# A real HTTP server on 127.0.0.1:<random port>, in a thread, for outbound calls in tests: it
# answers each request with the next scripted status (the last one repeats) and records the
# request line, headers and body.
class FakeHttp
  Request = Struct.new(:line, :headers, :body)

  attr_reader :requests

  # stall: true announces a large body and never sends it.
  def initialize(*statuses, stall: false)
    @stall = stall
    @statuses = statuses.empty? ? [200] : statuses
    @requests = []
    @server = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new { loop { answer(@server.accept) } }
  end

  def url = "http://127.0.0.1:#{@server.addr[1]}"

  def close
    @thread.kill
    @server.close
  end

  private

  def answer(client)
    line = client.gets.to_s.strip
    headers = {}
    while (header = client.gets) && header != "\r\n"
      name, value = header.split(":", 2)
      headers[name.downcase] = value.to_s.strip
    end
    length = headers["content-length"].to_i
    @requests << Request.new(line, headers, length.positive? ? client.read(length).to_s.force_encoding(Encoding::UTF_8) : "")
    status = (@statuses.size > 1) ? @statuses.shift : @statuses.first
    if @stall
      client.write("HTTP/1.1 #{status} Scripted\r\ncontent-length: 1000000\r\n\r\n")
      sleep
    end
    client.write("HTTP/1.1 #{status} Scripted\r\ncontent-type: application/json\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{}")
  ensure
    client&.close
  end
end

# A name resolver double for Colmena::PublicAddress: every host resolves to `addresses`.
FakeResolver = Struct.new(:addresses) do
  def getaddrinfo(*) = addresses.map { Addrinfo.ip(it) }
end
