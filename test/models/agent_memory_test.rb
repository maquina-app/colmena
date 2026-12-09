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

  test "the memory tool table is nexo_pack's, which intake runs in the cell" do
    manifest = Colmena.root.join("gems/nexo_pack/lib/nexo_pack/manifest.rb").read
    assert_includes manifest, "BUILTIN_TOOLS = #{AgentMemory::TOOLS.inspect}.freeze"
  end

  test "the key rule is colmena-runtime's, which checks it before a request leaves the worker" do
    memory = Colmena.root.join("gems/colmena-runtime/lib/colmena/memory.rb").read
    assert_includes memory, "KEY = #{AgentMemory::KEY.inspect}"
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
    assert_equal %w[started memory_saved finished], run.events.map(&:kind)
    assert_equal({"saved" => %w[last_seen_at seen], "deleted" => %w[stale]}, run.events.find_by(kind: "memory_saved").payload, "key names, sorted, never values")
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
    assert_equal [["memory_dropped", {"limit" => "keys", "keys" => staged_second.puts.keys.sort}], ["finished", {}]], second.events.where.not(kind: "started").map { [it.kind, it.payload] }
  end

  test "the byte limit is checked at commit" do
    value = "x" * 16_000
    run = running_run
    assert run.finish!("done", memory_writes: staged(70.times.to_h { ["k#{it}", value] }), broadcaster: @broadcaster)

    assert_equal "bytes", run.memory_dropped
    assert_equal 0, AgentMemory.count
  end

  test "a failed or cancelled run drops its writes and names their keys" do
    %w[failed cancelled].each do |status|
      run = running_run
      assert run.finish!(status, error: "boom", memory_writes: staged({"k" => 1, "a" => 2}, deletes: ["gone"]), broadcaster: @broadcaster)
      assert_equal({"keys" => %w[a gone k]}, run.events.find_by(kind: "memory_discarded").payload, status)
      assert_operator run.events.find_by(kind: "memory_discarded").id, :<, run.events.maximum(:id), "before the terminal event" if status == "failed"
    end

    assert_equal 0, AgentMemory.count
  end

  test "no memory step without writes, nor for an interrupted run" do
    done = running_run
    done.finish!("done", memory_writes: staged, broadcaster: @broadcaster)
    interrupted = running_run
    interrupted.finish!("interrupted", memory_writes: staged({"k" => 1}), broadcaster: @broadcaster)

    assert_empty RunEvent.where(kind: %w[memory_saved memory_discarded])
  end

  test "the listed rows never load the value, so none is decrypted" do
    AgentMemory.create!(package: @version.package, key: "contact", value: "maria@example.com", byte_size: 19)
    row = AgentMemory.listed.sole

    assert_equal "contact", row.key
    assert_raises(ActiveModel::MissingAttributeError) { row.value }
  end

  test "forget! removes the entry and audits its key, never its value" do
    package = @version.package
    memory = AgentMemory.create!(package:, key: "contact", value: "maria@example.com", byte_size: 19)

    memory.forget!(by: users(:maintainer))

    refute AgentMemory.exists?(memory.id)
    event = AuditEvent.find_by!(action: "memory.deleted")
    assert_equal [users(:maintainer), package, {"key" => "contact"}], [event.actor, event.subject, event.data]
    refute_includes event.data.to_json, "maria"
  end

  test "clear_memory! removes only this package's entries and audits keys and count" do
    package = @version.package
    other = Package.create!(name: "other-agent")
    %w[b a].each { AgentMemory.create!(package:, key: it, value: 1, byte_size: 1) }
    AgentMemory.create!(package: other, key: "kept", value: 1, byte_size: 1)

    assert_equal 2, package.clear_memory!(by: users(:owner))

    assert_equal %w[kept], AgentMemory.pluck(:key)
    assert_equal({"keys" => %w[a b], "count" => 2}, AuditEvent.find_by!(action: "memory.cleared").data)
  end

  test "clear_memory! on an empty store writes nothing" do
    assert_equal 0, @version.package.clear_memory!(by: users(:owner))
    assert_empty AuditEvent.where(action: "memory.cleared")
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
    [".", "..", "..."].each { refute AgentMemory.valid_key?(it), it }
    assert AgentMemory.valid_key?("customer.42")
    ["5512345678", "42"].each { refute AgentMemory.valid_key?(it), it }
    assert AgentMemory.stored_key?("5512345678"), "one saved before the rule can still be read and deleted"
    refute AgentMemory.stored_key?("..")
    refute AgentMemory.new(package: @version.package, key: "big", value: "x" * 16_384, byte_size: 16_386).valid?
    assert_nil AgentMemory.byte_size_of(Float::NAN)
  end
end
