# frozen_string_literal: true

require "test_helper"
require "roda"

# Group 0.4 (see VERIFICATION.md): Rack::MethodOverride parses any multipart POST, file
# parts included, before the app is reached, and Roda's disallow_file_uploads is app-wide
# and set too late to stop that. Hence Colmena::UploadLimit, placed before MethodOverride.
class UploadLimitVerifyTest < ColmenaTest
  BOUNDARY = "----ColmenaVerifyBoundary0b4e"

  # Counts the bytes anything reads from the body.
  class CountingInput
    attr_reader :bytes_read

    def initialize(string)
      @io = StringIO.new(string)
      @bytes_read = 0
    end

    def read(*arguments)
      @io.read(*arguments).tap { |chunk| @bytes_read += chunk.to_s.bytesize }
    end

    def rewind = @io.rewind
    def size = @io.size
  end

  def multipart(fields)
    parts = fields.map do |name, value|
      disposition = %(content-disposition: form-data; name="#{name}")
      if name == "package"
        "#{disposition}; filename=\"agent.nexo\"\r\ncontent-type: application/octet-stream\r\n\r\n#{value}\r\n"
      else
        "#{disposition}\r\n\r\n#{value}\r\n"
      end
    end
    parts.map { |part| "--#{BOUNDARY}\r\n#{part}" }.join + "--#{BOUNDARY}--\r\n"
  end

  def env_for(body, path: "/anything")
    Rack::MockRequest.env_for(path, :method => "POST", :input => CountingInput.new(body),
      "CONTENT_TYPE" => "multipart/form-data; boundary=#{BOUNDARY}",
      "CONTENT_LENGTH" => body.bytesize.to_s)
  end

  test "MethodOverride reads the whole multipart body and spools the file part" do
    body = multipart("package" => "PK" * 512)
    env = env_for(body)
    seen = nil
    app = Rack::MethodOverride.new(->(inner) { [200, {}, [(seen = inner).class.name]] })

    app.call(env)

    assert_equal body.bytesize, env["rack.input"].bytes_read
    assert_kind_of Tempfile, seen["rack.request.form_hash"]["package"][:tempfile]
    assert_equal 1, seen["rack.tempfiles"].size
  ensure
    env&.fetch("rack.tempfiles", nil)&.each(&:close!)
  end

  test "MethodOverride still honours _method sent alongside a file" do
    env = env_for(multipart("_method" => "PATCH", "package" => "PK"))

    Rack::MethodOverride.new(->(_) { [200, {}, []] }).call(env)

    assert_equal "PATCH", env["REQUEST_METHOD"]
  ensure
    env&.fetch("rack.tempfiles", nil)&.each(&:close!)
  end

  class GuardedApp < Roda
    plugin :disallow_file_uploads

    route do |r|
      r.post("packages") { "accepted #{r.POST.keys.join(",")}" }
      r.post("settings") { "accepted #{r.POST.keys.join(",")}" }
    end
  end

  test "disallow_file_uploads refuses a file part on every route of the app" do
    %w[/packages /settings].each do |path|
      error = assert_raises(Roda::RodaPlugins::DisallowFileUploads::Error, path) do
        GuardedApp.app.call(env_for(multipart("package" => "PK"), path: path))
      end
      assert_equal "Support for uploading files has been disabled", error.message
    end
  end

  test "disallow_file_uploads still accepts multipart fields without a file" do
    status, _, body = GuardedApp.app.call(env_for(multipart("name" => "x"), path: "/settings"))

    assert_equal 200, status
    assert_equal ["accepted name"], body
  end

  test "disallow_file_uploads is too late behind MethodOverride: the file is already spooled" do
    env = env_for(multipart("package" => "PK"), path: "/settings")

    status, _, body = Rack::MethodOverride.new(GuardedApp.app).call(env)

    assert_equal 200, status
    assert_equal ["accepted package"], body
    assert_kind_of Tempfile, env["rack.tempfiles"].first
  ensure
    env&.fetch("rack.tempfiles", nil)&.each(&:close!)
  end
end
