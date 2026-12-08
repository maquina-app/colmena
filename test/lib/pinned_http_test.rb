# frozen_string_literal: true

require "test_helper"

# A host's first address may be one this server can't reach (an IPv6 address with no IPv6 route
# here): Colmena::Webhook and OAuth go on to the next checked address instead of giving up.
# "::1" stands in for it, since FakeHttp listens on 127.0.0.1 only.
class PinnedHttpTest < ColmenaTest
  def setup
    @http = FakeHttp.new(200)
    @port = URI(@http.url).port
  end

  def teardown = @http.close

  test "an address that won't connect is skipped, and the request is sent once to the next" do
    webhook = Colmena::Webhook.new(resolver: FakeResolver.new(["::1", "127.0.0.1"]), public_only: false)

    assert_equal 200, webhook.post("http://hook.test:#{@port}/hook", {"ok" => true})
    request = @http.requests.sole
    assert_equal "POST /hook HTTP/1.1", request.line
    assert_equal "hook.test:#{@port}", request.headers["host"], "the URL's host, not the address"
  end

  test "when no address connects, nothing is sent and the send is unreachable" do
    webhook = Colmena::Webhook.new(resolver: FakeResolver.new(["::1"]), public_only: false)

    assert_equal :unreachable, webhook.post("http://hook.test:#{@port}/hook", {"ok" => true})
    assert_empty @http.requests
  end

  test "the last address's error is raised when none connects" do
    assert_raises(SystemCallError) do
      Colmena::PinnedHttp.start(URI("http://hook.test:#{@port}/"), ["::1"], open_timeout: 1, read_timeout: 1)
    end
  end
end
