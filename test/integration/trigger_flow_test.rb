# frozen_string_literal: true

require "test_helper"
require "openssl"

# A schedule created through the routes fires once per slot; a signed webhook starts an untrusted
# run that the worker holds for a person, which lands in the Inbox.
class TriggerFlowTest < RouteTest
  Supervisors = Struct.new(:connections) do
    def connection(version_id) = connections[version_id]
  end

  def teardown
    @socket&.close
    @worker&.close
  end

  test "schedule fires once" do
    Trigger.schedule.update_all(paused_at: Time.current) # the fixtures stay out of it
    sign_in_as users(:maintainer)
    travel_to Time.utc(2026, 12, 7, 12) do
      post "/triggers", {"kind" => "schedule", "name" => "morning", "package_id" => packages(:support_triage).id, "cron" => "0 9 * * *",
                         "time_zone" => "America/Mexico_City", "input" => %({"days": 1}), "overlap" => "queue"}, SAME_ORIGIN
      assert last_response.redirect?
    end
    trigger = Trigger.find_by!(name: "morning")
    assert_equal Time.utc(2026, 12, 7, 15), trigger.next_fire_at

    scheduler = Runtime::CronScheduler.new(broadcaster: Colmena::Broadcaster.new, log: Colmena::Log.new(StringIO.new))
    travel_to Time.utc(2026, 12, 7, 15, 0, 5) do
      assert_difference -> { Run.where(trigger:).count }, 1 do
        scheduler.tick
        scheduler.tick
      end
    end
    run = Run.where(trigger:).sole
    assert_equal ["schedule", {"days" => 1}, true], [run.source, run.payload, run.trusted_input]
    assert_equal Time.utc(2026, 12, 8, 15), trigger.reload.next_fire_at
  end

  test "webhook to inbox" do
    trigger = triggers(:linear_issues)
    body = JSON.generate("action" => "create", "data" => {"id" => "LIN-4821"}, "webhookTimestamp" => (Time.current.to_f * 1000).to_i)
    post "/hooks/#{trigger.slug}", body, {"HTTP_LINEAR_SIGNATURE" => OpenSSL::HMAC.hexdigest("SHA256", LINEAR_SECRET, body), "HTTP_LINEAR_DELIVERY" => "d-flow"}
    assert_equal 202, last_response.status
    run = Run.find(JSON.parse(last_response.body)["run_id"])

    @worker = FakeWorker.new(script: FakeWorker.holds_then_resumes)
    @socket = UNIXSocket.new(@worker.socket_path)
    connection = Runtime::WorkerConnection.new(@socket, version_id: run.package_version_id, backend: "landlock")
    claimed = Runtime::Dispatcher.new(supervisors: Supervisors.new({run.package_version_id => connection})).tick.sole
    held = Sync do
      connection.read # ready
      connection.write(Runtime::WorkerConnection.execute_message(claimed.id, payload: claimed.payload, trusted: claimed.trusted, approvals: claimed.approvals))
      connection.read
    end
    connection.handle(held)

    assert_equal false, @worker.requests.sole["trusted"]
    assert_equal "suspended", run.reload.status
    assert_includes Run.waiting, run

    sign_in_as users(:operator)
    get "/inbox/#{run.id}"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "reply_to_ticket"
  end
end
