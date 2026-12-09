# frozen_string_literal: true

require "test_helper"

# Runtime::Announcer's two jobs, called directly (no reactor: the test database is per fiber).
class AnnouncerTest < ColmenaTest
  def setup
    @announced = []
    @announcer = Runtime::Announcer.new(notifier: ->(run, reminder:) { @announced << [run.id, reminder] })
  end

  test "a new hold is announced while the run waits" do
    run = runs(:held_reply)

    assert @announcer.held(run.id)
    run.update_column(:status, "cancelling")
    refute @announcer.held(run.id), "a hold that's no longer suspended isn't announced"

    assert_equal [[run.id, false]], @announced
  end

  test "one reminder per hold, claimed once" do
    NotificationSetting.create!(id: 1, reminder_minutes: 30)
    due = runs(:held_reply)
    due.update_column(:held_at, 45.minutes.ago)
    fresh = runs(:held_refund)
    fresh.update_column(:held_at, 10.minutes.ago)
    gone = runs(:held_mcp)
    gone.update_columns(held_at: 2.hours.ago, status: "cancelled")

    assert_equal 1, @announcer.remind
    assert_equal 0, @announcer.remind, "already reminded"
    assert_equal [[due.id, true]], @announced
    refute_nil due.reload.reminded_at
  end

  test "never reminds when the setting says never" do
    runs(:held_reply).update_column(:held_at, 3.hours.ago)

    assert_equal 0, @announcer.remind
    assert_empty @announced
  end

  test "a failing trigger is announced" do
    announced = []
    announcer = Runtime::Announcer.new(trigger_notifier: ->(trigger) { announced << trigger.id })

    assert announcer.trigger_failing(triggers(:daily_refunds).id)
    refute announcer.trigger_failing(0)
    assert_equal [triggers(:daily_refunds).id], announced
  end

  test "a failed run is announced only when Avisos asks, and not past its trigger's failing streak" do
    announced = []
    on = false
    announcer = Runtime::Announcer.new(failure_notifier: ->(run) { announced << run.id }, failures_on: -> { on })
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    run.update_columns(status: "failed", finished_at: Time.current)

    refute announcer.run_failed(run.id), "off by default"
    on = true
    assert announcer.run_failed(run.id)
    refute announcer.run_failed(0)

    trigger = triggers(:daily_refunds)
    run.update_column(:trigger_id, trigger.id)
    trigger.update_column(:consecutive_failures, Trigger::FAILING_AT)
    refute announcer.run_failed(run.id), "the trigger's announcement covers it"
    trigger.update_column(:consecutive_failures, 1)
    assert announcer.run_failed(run.id)
    assert_equal [run.id, run.id], announced
  end

  test "an agent that keeps failing is announced once until a run of it finishes done" do
    announced = []
    announcer = Runtime::Announcer.new(failure_notifier: ->(run) { announced << run.id }, failures_on: -> { true })
    finish = ->(status, at) { Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner)).tap { it.update_columns(status:, finished_at: at) } }

    first = finish.call("failed", 5.minutes.ago)
    second = finish.call("interrupted", 4.minutes.ago)
    assert announcer.run_failed(first.id)
    refute announcer.run_failed(second.id), "same streak"
    finish.call("done", 3.minutes.ago)
    again = finish.call("failed", 2.minutes.ago)
    assert announcer.run_failed(again.id), "a done run ends the streak"
    assert_equal [first.id, again.id], announced
  end

  test "a trigger whose deliveries keep failing is announced" do
    announced = []
    broadcaster = Colmena::Broadcaster.new
    announcer = Runtime::Announcer.new(broadcaster:, delivery_notifier: ->(trigger) { announced << trigger.id })

    assert announcer.delivery_failing(triggers(:daily_refunds).id)
    refute announcer.delivery_failing(0)
    assert_equal [triggers(:daily_refunds).id], announced
    announcer.send(:announce, {delivery_failing: triggers(:monday_digest).id})
    assert_equal [triggers(:daily_refunds).id, triggers(:monday_digest).id], announced
  end

  test "an expired MCP sign-in is announced while it is expired" do
    announced = []
    announcer = Runtime::Announcer.new(mcp_notifier: ->(connection) { announced << connection.id })
    server = McpServer.new(name: "linear", transport: "http", url: "https://mcp.linear.example/mcp", auth_kind: "oauth", created_by: users(:owner))
    server.save!(validate: false)
    connection = McpConnection.create!(mcp_server: server, connected_by: users(:owner), connected_at: Time.current, token_endpoint: "https://a.example/token",
      resource: server.url, credentials: {"access_token" => "at"}, expired_at: Time.current)

    assert announcer.mcp_expired(connection.id)
    connection.update!(expired_at: nil)
    refute announcer.mcp_expired(connection.id), "someone signed in again meanwhile"
    assert_equal [connection.id], announced
  end
end
