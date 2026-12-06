# frozen_string_literal: true

require "test_helper"
require "tempfile"

# Group 0.3 (see VERIFICATION.md): Rack 3.2 spools a multipart file part to a Tempfile
# in BUFSIZE (1 MiB) reads, so a large .nexo upload never sits whole in memory, and a
# middleware can refuse on CONTENT_LENGTH before a single byte of the body is read.
class UploadStreamingTest < ColmenaTest
  BOUNDARY = "----ColmenaVerifyBoundary7d1f"
  CHUNK = Random.new(42).bytes(1024 * 1024)
  FILE_SIZE = 24 * CHUNK.bytesize

  # A rack.input that fails the test if anything reads it.
  class UnreadableInput
    def read(*) = raise("the body was read")
    def gets = raise("the body was read")
    def each = raise("the body was read")
    def rewind = raise("the body was read")
  end

  # Wraps the body to record the largest single read and to collect garbage between reads,
  # so RSS tracks what the parser keeps rather than when Ruby's GC happens to run (left to
  # itself, the 1 MiB slices it writes out pile up to ~40 MB before a collection, whatever
  # the file size).
  class TrackedInput
    attr_reader :largest_read

    def initialize(io)
      @io = io
      @largest_read = 0
    end

    def read(length = nil, buffer = nil)
      GC.start
      @largest_read = [@largest_read, length.to_i].max
      @io.read(length, buffer)
    end

    def rewind = @io.rewind
    def size = @io.size
  end

  # The shape of the refusal Colmena::UploadLimit will make, minus its routes and copy.
  class ContentLengthLimit
    def initialize(app, limit:)
      @app = app
      @limit = limit
    end

    def call(env)
      if env["CONTENT_LENGTH"].to_i > @limit
        [413, {"content-type" => "text/plain"}, ["Payload Too Large"]]
      else
        @app.call(env)
      end
    end
  end

  def rss_kb = File.read("/proc/self/status")[/^VmRSS:\s+(\d+)/, 1].to_i

  def multipart_body
    body = Tempfile.new(["upload", ".multipart"], binmode: true)
    body.write("--#{BOUNDARY}\r\n",
      %(content-disposition: form-data; name="package"; filename="agent.nexo"\r\n),
      "content-type: application/octet-stream\r\n\r\n")
    (FILE_SIZE / CHUNK.bytesize).times { body.write(CHUNK) }
    body.write("\r\n--#{BOUNDARY}--\r\n")
    body.flush
    body.rewind
    body
  end

  test "a 24 MB file part is spooled to a Tempfile without holding it in memory" do
    skip "measures RSS through /proc: Linux only" unless File.exist?("/proc/self/status")

    body = multipart_body
    input = TrackedInput.new(body)
    env = Rack::MockRequest.env_for("/packages", :method => "POST", :input => input,
      "CONTENT_TYPE" => "multipart/form-data; boundary=#{BOUNDARY}",
      "CONTENT_LENGTH" => body.size.to_s)

    GC.start
    before = rss_kb
    upload = Rack::Request.new(env).POST.fetch("package")
    growth_mb = (rss_kb - before) / 1024.0

    assert_kind_of Tempfile, upload[:tempfile]
    assert_equal "agent.nexo", upload[:filename]
    assert_equal FILE_SIZE, upload[:tempfile].size
    assert_equal Rack::Multipart::Parser::BUFSIZE, input.largest_read
    assert_operator growth_mb, :<, 12, "RSS grew #{growth_mb.round(1)} MB parsing a #{FILE_SIZE / 1024**2} MB upload"
  ensure
    upload&.dig(:tempfile)&.close!
    body&.close!
  end

  test "a Content-Length check refuses before the body is read" do
    app = ContentLengthLimit.new(->(env) { [200, {}, [Rack::Request.new(env).POST.to_s]] }, limit: 1024)
    env = Rack::MockRequest.env_for("/packages", :method => "POST", :input => UnreadableInput.new,
      "CONTENT_TYPE" => "multipart/form-data; boundary=#{BOUNDARY}",
      "CONTENT_LENGTH" => FILE_SIZE.to_s)

    status, = app.call(env)

    assert_equal 413, status
  end
end
