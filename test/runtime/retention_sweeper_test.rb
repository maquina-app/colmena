# frozen_string_literal: true

require "test_helper"

class RetentionSweeperTest < ColmenaTest
  test "purges content keeps usage" do
    broadcaster = Colmena::Broadcaster.new
    Setting.current.update_column(:run_retention_days, 90)
    old, recent = Array.new(2) { Run.start!(version: package_versions(:triage_140), payload: {"email" => "maria@example.com"}, started_by: users(:operator), broadcaster:) }
    [old, recent].each do |run|
      Run.claim(run.id, broadcaster:)
      run.reload.record_message!(position: 0, role: "user", content: "hola")
      run.record_usage!({"provider" => "openai", "cost" => "0.001", "input_tokens" => 5}, broadcaster:)
      run.finish!("done", result: {"ok" => true}, broadcaster:)
    end
    old.update_columns(finished_at: 100.days.ago)

    assert_equal 1, Runtime::RetentionSweeper.new(log: Colmena::Log.new(StringIO.new)).sweep

    old.reload
    assert old.purged?
    assert_equal [nil, nil, nil], [old.payload, old.result, old.error_message]
    assert_empty old.events
    assert_empty old.messages
    assert_equal [1, 1000, 5], [old.usage_records.count, old.cost_micros, old.input_tokens]
    refute recent.reload.purged?
    assert_equal %w[started finished], recent.events.map(&:kind)
    assert_equal 0, Runtime::RetentionSweeper.new.sweep, "already purged"
  end

  test "a purged run loses its saved files in the same pass" do
    broadcaster = Colmena::Broadcaster.new
    Setting.current.update_column(:run_retention_days, 30)
    old, recent = Array.new(2) { Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:) }
    [old, recent].each do |run|
      Run.claim(run.id, broadcaster:)
      RunOutput.store!(run:, name: "report.html", content_type: "text/html", content: "<p>report</p>")
      run.reload.finish!("failed", error: "boom", broadcaster:)
    end
    old.update_columns(finished_at: 31.days.ago)

    assert_equal 1, Runtime::RetentionSweeper.new(log: Colmena::Log.new(StringIO.new)).sweep

    assert old.reload.purged?
    assert_empty old.outputs
    assert_equal ["report.html"], recent.outputs.pluck(:name), "a failed run's files are kept until retention"
  end

  test "nothing is purged without a retention setting" do
    Setting.current.update_column(:run_retention_days, nil)

    assert_equal 0, Runtime::RetentionSweeper.new.sweep
  end

  test "prunes old deliveries every pass, whatever the run setting" do
    hook = triggers(:linear_issues)
    hook.deliveries.create!(status: "bad_signature", received_at: 8.days.ago)
    kept = hook.deliveries.create!(status: "accepted", delivery_id: "x", received_at: 40.days.ago)

    assert_equal 1, Runtime::RetentionSweeper.new(log: Colmena::Log.new(StringIO.new)).prune_deliveries
    assert_equal [kept.id], Delivery.pluck(:id)
  end

  test "purges memory entries not written within the retention days, only with the setting" do
    package = packages(:support_triage)
    old = AgentMemory.create!(package:, key: "old", value: 1, byte_size: 1, updated_at: 100.days.ago)
    AgentMemory.create!(package:, key: "fresh", value: 2, byte_size: 1)
    log = StringIO.new

    Setting.current.update_column(:run_retention_days, nil)
    Runtime::RetentionSweeper.new(log: Colmena::Log.new(log)).sweep
    assert AgentMemory.exists?(old.id), "kept while the setting is nil"

    Setting.current.update_column(:run_retention_days, 90)
    Runtime::RetentionSweeper.new(log: Colmena::Log.new(log)).sweep
    assert_equal %w[fresh], AgentMemory.pluck(:key)
    assert_includes log.string, "event=retention.memories_purged count=1"
  end

  test "prunes claimed and expired password reset links every pass" do
    live = PasswordReset.issue!(user: users(:operator), by: nil, via: "cli")
    PasswordReset.issue!(user: users(:viewer), by: nil, via: "cli").update_column(:claimed_at, Time.current)
    io = StringIO.new

    assert_equal 1, Runtime::RetentionSweeper.new(log: Colmena::Log.new(io)).prune_password_resets
    assert_equal [live.id], PasswordReset.pluck(:id)
    assert_includes io.string, "event=retention.password_resets_pruned count=1"
  end
end
