# frozen_string_literal: true

require "test_helper"

# A worker's `token` request answered by the host (Runtime::WorkerConnection#token_reply through
# Runtime::TokenBroker). Called synchronously: the test database is per fiber.
class TokenBridgeTest < ColmenaTest
  include OAuthFixtures

  # A broker whose first refresh lock lets another request run to the end first: the second
  # request found the token expiring before the first one refreshed it.
  class RacingBroker < Runtime::TokenBroker
    attr_accessor :racer

    def synchronize(id, &)
      racer, self.racer = self.racer, nil
      racer&.call
      super
    end
  end

  def setup
    @version = package_versions(:triage_140)
    @server = oauth_server!
    bind!(@version, @server)
  end

  test "worker gets fresh token" do
    connect!(@server, access_expires_at: 30.seconds.from_now)
    transport = FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => [200, {"access_token" => "at-2", "refresh_token" => "rt-2", "expires_in" => 3600}])
    broker = RacingBroker.new(transport:)
    connection = Runtime::WorkerConnection.new(nil, version_id: @version.id, token_broker: broker)
    first = nil
    broker.racer = -> { first = connection.token_reply({"type" => "token", "request_id" => "a" * 32, "server" => "linear"}) }

    second = connection.token_reply({"type" => "token", "request_id" => "b" * 32, "server" => "linear"})

    assert_equal({"type" => "token", "request_id" => "a" * 32, "access_token" => "at-2"}, first)
    assert_equal({"type" => "token", "request_id" => "b" * 32, "access_token" => "at-2"}, second)
    assert_equal 1, transport.posts_to(FakeOAuth::TOKEN_URL).size, "refreshed once for both requests"

    assert_equal({"type" => "token", "request_id" => "c" * 32, "error" => "mcp github: not bound"},
      connection.token_reply({"type" => "token", "request_id" => "c" * 32, "server" => "github"}))
    other = Runtime::WorkerConnection.new(nil, version_id: package_versions(:triage_132).id, token_broker: broker)
    assert_equal({"type" => "token", "request_id" => "d" * 32, "error" => "mcp linear: not bound"},
      other.token_reply({"type" => "token", "request_id" => "d" * 32, "server" => "linear"}))
    assert_nil connection.token_reply({"type" => "token", "request_id" => "not hex", "server" => "linear"})
  end

  test "the reply never carries the refresh token or the client secret" do
    connect!(@server, access_expires_at: 1.minute.ago).tap { it.update!(credentials: it.credentials.merge("client_secret" => "cs-1")) }
    transport = FakeOAuth.new("POST #{FakeOAuth::TOKEN_URL}" => [200, {"access_token" => "at-2", "refresh_token" => "rt-2"}])
    reply = Runtime::TokenBroker.new(transport:).answer({"request_id" => "e" * 32, "server" => "linear"}, version_id: @version.id)

    assert_equal %w[access_token request_id type], reply.keys.sort
    refute_match(/rt-|cs-1/, JSON.generate(reply))
    assert_equal "cs-1", transport.posts_to(FakeOAuth::TOKEN_URL).sole.last["client_secret"]
  end

  test "refreshes of one connection take turns" do
    broker = Runtime::TokenBroker.new
    order = []
    Sync do |task|
      tasks = 2.times.map do |index|
        task.async do
          broker.synchronize(7) do
            order << [:in, index]
            sleep 0.01
            order << [:out, index]
          end
        end
      end
      tasks.each(&:wait)
    end

    assert_equal [[:in, 0], [:out, 0], [:in, 1], [:out, 1]], order
  end

  test "a worker past the per-window cap gets an error until the window moves on" do
    connect!(@server, access_expires_at: 10.minutes.from_now)
    now = 0.0
    broker = Runtime::TokenBroker.new(transport: FakeOAuth.new, clock: -> { now })
    ask = -> { broker.answer({"request_id" => "e" * 32, "server" => "linear"}, version_id: @version.id) }

    Runtime::TokenBroker::RATE.times { assert_equal "at-0", ask.call["access_token"] }
    assert_equal "mcp linear: too many token requests", ask.call["error"]

    now += Runtime::TokenBroker::WINDOW + 1
    assert_equal "at-0", ask.call["access_token"]
  end
end
