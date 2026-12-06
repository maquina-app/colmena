# frozen_string_literal: true

require "test_helper"

class SupervisorTest < ColmenaTest
  test "restart marks only that version's runs interrupted" do
    broadcaster = Colmena::Broadcaster.new
    mine = package_versions(:triage_140)
    other = package_versions(:triage_132)
    running, cancelling, queued = Array.new(3) { Run.start!(version: mine, payload: {}, started_by: users(:operator), broadcaster:) }
    elsewhere = Run.start!(version: other, payload: {}, started_by: users(:operator), broadcaster:)
    [running, cancelling, elsewhere].each { Run.claim(it.id, broadcaster:) }
    cancelling.reload.cancel!(by: users(:operator), broadcaster:)
    log = StringIO.new

    ids = Runtime::Supervisor.new(mine.id, broadcaster:, log: Colmena::Log.new(log)).died!(:exited)

    assert_equal [running.id, cancelling.id].sort, ids.sort
    assert_equal %w[interrupted interrupted queued running], [running, cancelling, queued, elsewhere].map { it.reload.status }
    assert_equal %w[started interrupted], running.events.map(&:kind)
    assert_includes log.string, "event=worker.died package_version_id=#{mine.id} status=exited count=2"
  end

  test "supervisors want active versions and versions with runs in a worker" do
    run = Run.start!(version: package_versions(:triage_132), payload: {}, started_by: users(:operator), broadcaster: Colmena::Broadcaster.new)

    assert_equal [package_versions(:triage_140).id], Runtime::Supervisors.wanted
    Run.claim(run.id, broadcaster: Colmena::Broadcaster.new)
    assert_equal [package_versions(:triage_132).id, package_versions(:triage_140).id].sort, Runtime::Supervisors.wanted
  end

  test "on boot, runs a previous process left in a worker are interrupted" do
    broadcaster = Colmena::Broadcaster.new
    running, queued, other = [:triage_140, :triage_140, :triage_132].map do
      Run.start!(version: package_versions(it), payload: {}, started_by: users(:operator), broadcaster:)
    end
    [running, other].each { Run.claim(it.id, broadcaster:) }
    log = StringIO.new

    ids = Runtime::Supervisors.new(broadcaster:, log: Colmena::Log.new(log)).recover

    assert_equal [running.id, other.id].sort, ids.sort
    assert_equal %w[interrupted queued interrupted], [running, queued, other].map { it.reload.status }
    assert_includes log.string, "event=runs.interrupted status=server_restart count=2"
  end
end
