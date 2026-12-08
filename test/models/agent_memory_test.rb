# frozen_string_literal: true

require "test_helper"

# Colmena.memory's store: writes staged per run (AgentMemory::Staged) reach agent_memories only
# when the run finishes done (Run#finish!), and the limits are checked there on the database.
class AgentMemoryTest < ColmenaTest
  def setup
    @version = package_versions(:triage_140)
    @broadcaster = Colmena::Broadcaster.new
  end

  def running_run(trusted_input: true)
    run = Run.start!(version: @version, payload: {}, started_by: users(:operator), trusted_input:, broadcaster: @broadcaster)
    Run.claim(run.id, broadcaster: @broadcaster)
    run.reload
  end

  def staged(puts = {}, deletes: [], trusted: true)
    AgentMemory::Staged.new.tap do |writes|
      puts.each { |key, value| writes.put(key, value, byte_size: AgentMemory.byte_size_of(value), trusted:) }
      deletes.each { writes.delete(it) }
    end
  end

  test "a done run applies its puts and deletes in the finish transaction" do
    package = @version.package
    AgentMemory.create!(package:, key: "stale", value: "x", byte_size: 3)
    run = running_run

    assert run.finish!("done", result: {"ok" => true}, memory_writes: staged({"last_seen_at" => "2026-12-08T09:00:00Z", "seen" => [1, 2]}, deletes: ["stale"]),
      broadcaster: @broadcaster)

    assert_equal %w[last_seen_at seen], package.memories.order(:key).pluck(:key)
    memory = package.memories.find_by(key: "seen")
    assert_equal [[1, 2], 5, true, run.id], [memory.value, memory.byte_size, memory.trusted, memory.written_by_run_id]
    assert_nil run.memory_dropped
    assert_equal %w[started finished], run.events.map(&:kind)
  end

  test "limits are checked at commit: the second of two 150-key runs is dropped and still done" do
    first, second = running_run, running_run
    writes = ->(prefix) { staged(150.times.to_h { ["#{prefix}_#{it}", it] }) }
    staged_first, staged_second = writes.call("a"), writes.call("b")

    assert first.finish!("done", memory_writes: staged_first, broadcaster: @broadcaster)
    assert second.finish!("done", memory_writes: staged_second, broadcaster: @broadcaster)

    assert_equal "done", second.reload.status
    assert_equal "keys", second.memory_dropped
    assert_equal 150, AgentMemory.where(package_id: @version.package_id).count
    refute AgentMemory.exists?(key: "b_0"), "the second run's keys are absent"
    assert_equal [["memory_dropped", {"limit" => "keys"}], ["finished", {}]], second.events.where.not(kind: "started").map { [it.kind, it.payload] }
  end

  test "the byte limit is checked at commit" do
    value = "x" * 16_000
    run = running_run
    assert run.finish!("done", memory_writes: staged(70.times.to_h { ["k#{it}", value] }), broadcaster: @broadcaster)

    assert_equal "bytes", run.memory_dropped
    assert_equal 0, AgentMemory.count
  end

  test "a failed or cancelled run drops its writes" do
    %w[failed cancelled].each do |status|
      run = running_run
      assert run.finish!(status, error: "boom", memory_writes: staged({"k" => 1}), broadcaster: @broadcaster)
    end

    assert_equal 0, AgentMemory.count
  end

  test "a committed put always moves updated_at, and the last commit wins" do
    travel_to 2.days.ago do
      running_run.finish!("done", memory_writes: staged({"k" => 1}), broadcaster: @broadcaster)
    end
    before = AgentMemory.sole.updated_at

    running_run.finish!("done", memory_writes: staged({"k" => 1}), broadcaster: @broadcaster)
    assert_operator AgentMemory.sole.updated_at, :>, before, "same value, new updated_at"

    running_run.finish!("done", memory_writes: staged({"k" => 2}, trusted: false), broadcaster: @broadcaster)
    assert_equal [2, false], AgentMemory.sole.values_at(:value, :trusted)
  end

  test "the value is encrypted and keys are validated" do
    memory = AgentMemory.create!(package: @version.package, key: "contact", value: {"email" => "maria@example.com"}, byte_size: 31)
    raw = AgentMemory.connection.select_value("SELECT value FROM agent_memories WHERE id = #{memory.id}")

    refute_includes raw, "maria@example.com"
    assert_equal({"email" => "maria@example.com"}, memory.reload.value)
    refute AgentMemory.new(package: @version.package, key: "Bad Key", value: 1, byte_size: 1).valid?
    refute AgentMemory.new(package: @version.package, key: "big", value: "x" * 16_384, byte_size: 16_386).valid?
    assert_nil AgentMemory.byte_size_of(Float::NAN)
  end
end
