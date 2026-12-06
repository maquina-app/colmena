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
end
