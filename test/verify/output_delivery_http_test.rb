# frozen_string_literal: true

require "test_helper"
require "async"
require "socket"

# Run outputs (see VERIFICATION.md): Runtime::OutputSender posts bodies up to
# OutputDelivery::MAX_BODY (15 MiB) through Colmena::Webhook inside the Falcon reactor. Net::HTTP
# must send the whole body without blocking other fibers, and its write and read timeouts must
# still fire there, so a receiver that never reads or never answers can't hold the sender.
# No database inside Sync (the test database is per fiber).
class OutputDeliveryHttpTest < ColmenaTest
  BODY = "x" * OutputDelivery::MAX_BODY

  test "a 15 MiB body arrives whole while other fibers keep running" do
    http = FakeHttp.new(200)
    ticks = 0
    status = Sync do |task|
      ticker = task.async do
        loop do
          ticks += 1
          sleep 0.01
        end
      end
      result = Colmena::Webhook.new(public_only: false, timeout: 30).post("#{http.url}/hook", BODY, headers: {"X-Colmena-Delivery" => "d-1"})
      ticker.stop
      result
    end

    assert_equal 200, status
    assert_equal [OutputDelivery::MAX_BODY, "d-1"], [http.requests.sole.body.bytesize, http.requests.sole.headers["x-colmena-delivery"]]
    assert_operator ticks, :>, 0, "the reactor ran other fibers during the send"
  ensure
    http&.close
  end

  test "a receiver that never reads hits the write timeout; one that never answers hits the read timeout" do
    silent = TCPServer.new("127.0.0.1", 0)
    held = []
    acceptor = Thread.new { loop { held << silent.accept } } # accepts, then never reads nor answers
    url = "http://127.0.0.1:#{silent.addr[1]}/hook"

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    status = Sync { Colmena::Webhook.new(public_only: false, timeout: 1).post(url, BODY) }
    assert_equal :unreachable, status
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    status = Sync { Colmena::Webhook.new(public_only: false, timeout: 1).post(url, "{}") }
    assert_equal :unreachable, status, "a small body is written, then the answer never comes"
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  ensure
    acceptor&.kill
    held.each(&:close)
    silent&.close
  end

  test "the deadline bounds the whole send, whatever the per-operation timeout" do
    silent = TCPServer.new("127.0.0.1", 0)
    held = []
    acceptor = Thread.new { loop { held << silent.accept } } # accepts, then never answers
    url = "http://127.0.0.1:#{silent.addr[1]}/hook"

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    status = Sync { Colmena::Webhook.new(public_only: false, timeout: 30, deadline: 1).post(url, "{}") }
    assert_equal :unreachable, status
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  ensure
    acceptor&.kill
    held.each(&:close)
    silent&.close
  end
end
