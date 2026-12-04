# frozen_string_literal: true

require "test_helper"

class PushTest < Minitest::Test
  include NexoPackTest

  TOKEN = "col_pat_#{"a" * 32}"

  def test_push_sends_bearer_and_file
    stub = stub_request(:post, "https://colmena.example.com/api/packages")
      .with(headers: {"Authorization" => "Bearer #{TOKEN}", "Accept" => "application/json"}) { |request|
        request.body.include?(%(Content-Disposition: form-data; name="package"; filename="support-triage-1.5.0.nexo")) &&
          request.body.include?("Content-Type: application/octet-stream")
      }
      .to_return(status: 201, body: {url: "https://colmena.example.com/agents/support-triage/versions/1.5.0"}.to_json)

    with_fixture("good_package") do |dir|
      status, out, err = nexo_pack("push", dir, "--to", "https://colmena.example.com/", env: {"COLMENA_TOKEN" => TOKEN})

      assert_equal 0, status, err
      assert_match %r{^https://colmena.example.com/agents/support-triage/versions/1.5.0$}, out
      refute_includes out + err, TOKEN
    end
    assert_requested stub
  end

  def test_refusals_and_errors_never_show_the_token
    with_fixture("good_package") do |dir|
      assert_equal 2, nexo_pack("push", dir, "--to", "http://colmena.example.com", env: {"COLMENA_TOKEN" => TOKEN}).first
      assert_equal 2, nexo_pack("push", dir, "--to", "https://colmena.example.com", env: {"COLMENA_TOKEN" => "secret"}).first
      assert_equal 2, nexo_pack("push", dir, env: {"COLMENA_TOKEN" => TOKEN}).first

      file = File.join(dir, "support-triage-1.5.0.nexo")
      nexo_pack("pack", dir)
      {401 => "token refused", 413 => "package too large", 500 => "push failed: HTTP 500"}.each do |code, message|
        stub_request(:post, "http://localhost:4015/api/packages").to_return(status: code, body: "")
        status, out, err = nexo_pack("push", file, "--to", "http://localhost:4015", env: {"COLMENA_TOKEN" => TOKEN})
        assert_equal [1, "#{message}\n"], [status, err]
        refute_includes out + err, TOKEN
      end

      stub_request(:post, "http://localhost:4015/api/packages").to_return(status: 422,
        body: {error: "Not packable", findings: [{stage: "s3", category: "Nexo/NoShell", severity: "high", path: "a.rb", line: 2, message: "system runs a process"}]}.to_json)
      status, _, err = nexo_pack("push", file, "--to", "http://localhost:4015", env: {"COLMENA_TOKEN" => TOKEN})
      assert_equal 1, status
      assert_match(/\ANot packable\na\.rb:2  high     Nexo\/NoShell  system runs a process\n\z/, err)

      stub_request(:post, "http://localhost:4015/api/packages").to_raise(Errno::ECONNREFUSED)
      assert_equal [1, "push failed: Errno::ECONNREFUSED\n"], nexo_pack("push", file, "--to", "http://localhost:4015", env: {"COLMENA_TOKEN" => TOKEN}).values_at(0, 2)
    end
  end

  def test_the_filename_cannot_break_the_multipart_body
    stub = stub_request(:post, "https://colmena.example.com/api/packages")
      .with { |request| request.body.include?(%(filename="a__b_.nexo")) }
      .to_return(status: 201, body: {url: "u"}.to_json)

    with_fixture("good_package") do |dir|
      nexo_pack("pack", dir)
      file = File.join(dir, %(a"\rb\n.nexo))
      FileUtils.mv(File.join(dir, "support-triage-1.5.0.nexo"), file)
      assert_equal 0, nexo_pack("push", file, "--to", "https://colmena.example.com", env: {"COLMENA_TOKEN" => TOKEN}).first
    end
    assert_requested stub
  end
end
