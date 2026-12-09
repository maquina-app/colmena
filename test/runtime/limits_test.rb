# frozen_string_literal: true

require "test_helper"

class LimitsTest < ColmenaTest
  test "max cost cancels run" do
    broadcaster = Colmena::Broadcaster.new
    version = package_versions(:triage_140)
    version.update_column(:manifest, version.manifest.merge("limits" => {"max_cost_usd" => 0.005}))
    run = Run.start!(version:, payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    worker = broadcaster.subscribe("worker:#{version.id}")
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: version.id, broadcaster:)
    usage = {"type" => "usage", "run_id" => run.id, "provider" => "openai", "model" => "gpt-4.1-mini", "input_tokens" => 10, "output_tokens" => 1}

    connection.handle(usage.merge("cost" => "0.004"))
    assert_equal "running", run.reload.status, "under the cap"

    connection.handle(usage.merge("cost" => "0.002"))

    assert_equal ["cancelling", "max_cost", nil], run.reload.values_at(:status, :cancel_reason, :cancel_requested_by_id)
    assert_equal ["limit", {"reason" => "max_cost", "usd" => 0.005}], [run.events.last.kind, run.events.last.payload]
    assert_equal({cancel: run.id}, worker.pop(timeout: 0))
    assert_equal 6000, run.cost_micros
  end

  test "an unbounded max cost in the manifest means no cap" do
    version = package_versions(:triage_140)
    [Float::INFINITY, 10**400, 1_000_001, -1, "5"].each do |cap|
      version.update_column(:manifest, version.manifest.merge("limits" => {"max_cost_usd" => cap}))
      assert_nil version.limits["max_cost_usd"], cap.inspect
    end
    version.update_column(:manifest, version.manifest.merge("limits" => {"max_cost_usd" => 1_000_000}))
    assert_equal 1_000_000, version.limits["max_cost_usd"]
  end

  test "a run past the line cap fails and the worker is told to stop" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    socket = StringIO.new
    connection = Runtime::WorkerConnection.new(socket, version_id: run.package_version_id, broadcaster:, max_lines: 4)
    inbox = connection.instance_variable_get(:@inboxes)[run.id] = Thread::Queue.new
    event = {"type" => "event", "run_id" => run.id, "kind" => "tool", "payload" => {"tool" => "search"}}

    connection.handle({"type" => "message", "run_id" => run.id, "position" => 0, "role" => "user", "content" => "hi"})
    2.times { connection.handle(event) }
    assert_equal "running", run.reload.status, "the started event counts too: 4 lines, at the cap"

    connection.handle(event)
    connection.handle(event)

    assert_equal "failed", run.reload.status
    assert_match(/\Atoo_many_lines: .*more than 4 /, run.error_message)
    assert_equal 3, run.events.where(kind: "tool").count + run.messages.count
    assert_equal :result, inbox.pop(timeout: 0), "the waiting execute ends"
    assert_equal({"type" => "cancel", "run_id" => run.id}, JSON.parse(socket.string.lines.last))
  end

  test "a worker can't report host-only events or another version's runs" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: package_versions(:triage_132).id, broadcaster:)
    mine = Runtime::WorkerConnection.new(StringIO.new, version_id: run.package_version_id, broadcaster:)

    connection.handle({"type" => "result", "run_id" => run.id, "status" => "done"})
    mine.handle({"type" => "event", "run_id" => run.id, "kind" => "finished", "payload" => {}})

    assert_equal "running", run.reload.status
    assert_equal %w[started], run.events.map(&:kind)
  end

  test "a run cancelled before its turn is finished, never sent" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    socket = StringIO.new
    connection = Runtime::WorkerConnection.new(socket, version_id: run.package_version_id, broadcaster:)
    connection.reserve(run.id)
    run.reload.cancel!(by: users(:operator), broadcaster:)

    connection.cancel(run.id)
    connection.execute(run.id, payload: {}, timeout: 5)

    assert_equal "", socket.string, "neither execute nor cancel reached the worker"
    assert_equal "cancelled", run.reload.status
    assert connection.free?
  end

  test "a held call suspends the run, frees its slot, and a cancel still reaches the worker" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    socket = StringIO.new
    connection = Runtime::WorkerConnection.new(socket, version_id: run.package_version_id, broadcaster:)
    connection.reserve(run.id)
    inbox = connection.instance_variable_get(:@inboxes)[run.id] = Thread::Queue.new

    connection.handle({"type" => "event", "run_id" => run.id, "kind" => "held", "payload" => {"tool" => "reply_to_ticket", "capability" => "write"}})

    assert_equal "suspended", run.reload.status
    assert_equal :held, inbox.pop(timeout: 0), "the waiting execute ends, so the timeout stops and the slot is freed"
    assert_equal %w[started held], run.events.map(&:kind)

    assert run.cancel!(by: users(:operator), broadcaster:)
    Sync { connection.cancel(run.id) }
    assert_equal({"type" => "cancel", "run_id" => run.id}, JSON.parse(socket.string.lines.last))
    connection.handle({"type" => "result", "run_id" => run.id, "status" => "cancelled"})
    assert_equal "cancelled", run.reload.status
  end

  test "an oversized held event still suspends, without its arguments" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: run.package_version_id, broadcaster:)
    payload = {"awaiting" => "approval", "tool" => "reply_to_ticket", "capability" => "write", "key" => "write:k", "pending" => 1, "args" => {"body" => "x" * 70_000}}

    connection.handle({"type" => "event", "run_id" => run.id.to_s, "kind" => "held", "payload" => payload})

    assert_equal "suspended", run.reload.status
    assert_equal({"awaiting" => "approval", "tool" => "reply_to_ticket", "capability" => "write", "key" => "write:k", "pending" => 1, "args" => nil, "args_omitted" => true},
      run.pending_hold.payload)
  end

  test "an unknown awaiting is recorded as an approval without arguments" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: run.package_version_id, broadcaster:)

    connection.handle({"type" => "event", "run_id" => run.id, "kind" => "held", "payload" => {"awaiting" => "magic", "tool" => "t", "args" => {"a" => 1}}})

    assert_equal({"awaiting" => "approval", "tool" => "t"}, run.reload.pending_hold.payload)
  end

  test "resume writes the message, waits for the result and frees the slot" do
    broadcaster = Colmena::Broadcaster.new
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:operator), broadcaster:)
    Run.claim(run.id, broadcaster:)
    socket = StringIO.new
    connection = Runtime::WorkerConnection.new(socket, version_id: run.package_version_id, broadcaster:)
    connection.handle({"type" => "event", "run_id" => run.id, "kind" => "held", "payload" => {"awaiting" => "approval", "tool" => "t"}})

    # Socket work only inside the reactor (the test database is per fiber): the result line's
    # arrival is the inbox push #route makes.
    busy = Sync do |task|
      resuming = task.async { connection.resume(run.id, input: {approved: false, note: "No"}, timeout: 5) }
      taken = !connection.free?
      connection.instance_variable_get(:@inboxes).fetch(run.id).push(:result)
      resuming.wait
      taken
    end

    assert busy, "a resumed run takes a slot again"
    assert connection.free?
    assert_equal({"type" => "resume", "run_id" => run.id, "input" => {"approved" => false, "note" => "No"}}, JSON.parse(socket.string.lines.last))
  end

  test "a resume for a run the worker no longer holds interrupts it" do
    broadcaster = Colmena::Broadcaster.new
    run = runs(:held_reply)
    run.update_column(:status, "running")
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: run.package_version_id, broadcaster:)

    connection.resume(run.id, input: {approved: true}, timeout: 5)

    assert_equal "interrupted", run.reload.status
  end
end
