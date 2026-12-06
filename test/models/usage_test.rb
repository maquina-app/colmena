# frozen_string_literal: true

require "test_helper"

class UsageTest < ColmenaTest
  test "cost stored as micros" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner), broadcaster: Colmena::Broadcaster.new)

    record = UsageRecord.from_worker(run, {"provider" => "openai", "model" => "gpt-4.1-mini", "input_tokens" => 1842, "output_tokens" => 312, "cost" => "0.0042"})

    assert_equal 4200, record.cost_micros
    assert_kind_of Integer, record.cost_micros
    assert_equal 4200, UsageRecord.from_worker(run, {"cost" => 0.0042}).cost_micros
    assert_nil UsageRecord.from_worker(run, {"cost" => nil}).cost_micros, "no price"
    assert_nil UsageRecord.from_worker(run, {"cost" => "lots"}).cost_micros
    assert_equal 0, UsageRecord.from_worker(run, {"input_tokens" => "9"}).input_tokens
  end

  test "usage adds to the run's totals" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner), broadcaster:)
    2.times { run.record_usage!({"provider" => "openai", "model" => "gpt-4.1-mini", "input_tokens" => 100, "output_tokens" => 10, "cost" => "0.001"}, broadcaster:) }

    assert_equal [200, 20, 2000, "openai", "gpt-4.1-mini"], run.reload.values_at(:input_tokens, :output_tokens, :cost_micros, :provider, :model)
    assert_equal 2, run.usage_records.count
  end
end
