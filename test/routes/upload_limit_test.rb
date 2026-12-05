# frozen_string_literal: true

require "test_helper"

class UploadLimitTest < RouteTest
  # A body that fails the test if anything reads it.
  class UnreadableInput
    def read(*) = raise("the body was read")
    def gets = raise("the body was read")
    def each = raise("the body was read")
    def rewind = nil
  end

  test "oversized upload is refused before parsing" do
    [Colmena::UploadLimit::MAX_BYTES + 1, nil].product(%w[/packages /api/packages]).each do |length, path|
      env = Rack::MockRequest.env_for(path, :method => "POST", "CONTENT_TYPE" => "multipart/form-data; boundary=x", :input => UnreadableInput.new)
      length ? env["CONTENT_LENGTH"] = length.to_s : env.delete("CONTENT_LENGTH")
      status, = app.call(env)

      assert_equal 413, status, "#{path} with content-length #{length.inspect}"
    end
  end

  test "file upload elsewhere is refused" do
    sign_in_as users(:owner)
    file = Rack::Test::UploadedFile.new(StringIO.new("hello"), "text/plain", original_filename: "note.txt")
    post "/secrets", {"name" => "notes", "value" => "x", "attachment" => file}, SAME_ORIGIN

    assert_equal 413, last_response.status
    refute Secret.exists?(name: "notes")

    post "/secrets", {"name" => "notes", "value" => "a-value"}, SAME_ORIGIN
    assert last_response.redirect?
  end

  test "every multipart subtype is refused outside the upload paths" do
    ["multipart/mixed; boundary=x", "Multipart/Related; boundary=x", " multipart/form-data; boundary=x"].each do |type|
      env = Rack::MockRequest.env_for("/session", :method => "POST", "CONTENT_TYPE" => type, :input => UnreadableInput.new)
      env.delete("CONTENT_LENGTH")
      status, = app.call(env)

      assert_equal 413, status, type
    end
  end
end
