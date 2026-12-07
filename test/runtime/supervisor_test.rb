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

  test "supervisors want active versions and versions with queued or in-worker runs" do
    broadcaster = Colmena::Broadcaster.new
    retired = package_versions(:triage_132)
    both = [retired.id, package_versions(:triage_140).id].sort
    assert_equal [package_versions(:triage_140).id], Runtime::Supervisors.wanted

    run = Run.start!(version: retired, payload: {}, started_by: users(:operator), broadcaster:)
    assert_equal both, Runtime::Supervisors.wanted, "a queued run on a retired version keeps its worker"
    Run.claim(run.id, broadcaster:)
    assert_equal both, Runtime::Supervisors.wanted
    run.reload.finish!("done", broadcaster:)
    assert_equal [package_versions(:triage_140).id], Runtime::Supervisors.wanted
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

  test "forwards cancels and resumes to the connection" do
    broadcaster = Colmena::Broadcaster.new
    version = package_versions(:triage_140)
    calls = []
    connection = Struct.new(:calls) do
      def cancel(id) = calls << [:cancel, id]

      def resume(id, input:, timeout:) = calls << [:resume, id, input, timeout]
    end.new(calls)
    supervisor = Runtime::Supervisor.new(version.id, broadcaster:, log: Colmena::Log.new(StringIO.new))

    Sync do |task|
      forwarder = task.async { supervisor.send(:forward, it, connection, {"timeout" => 300}) }
      broadcaster.publish("worker:#{version.id}", {cancel: 7})
      broadcaster.publish("worker:#{version.id}", {resume: 8, input: {approved: true}})
      sleep 0.01
      forwarder.cancel
    end

    assert_equal [[:cancel, 7], [:resume, 8, {approved: true}, 300]], calls
  end

  test "a reconfigure restarts only the matching running supervisors" do
    restarted = []
    fake = Struct.new(:version_id, :restarted) do
      def restart! = restarted << version_id

      def run(_task) = nil
    end
    task = Struct.new(:tasks) do
      def async = Struct.new(:cancel).new(nil)
    end.new
    supervisors = Runtime::Supervisors.new(supervisor: ->(id) { fake.new(id, restarted) }, log: Colmena::Log.new(StringIO.new))
    supervisors.reconcile(task)

    assert_equal [package_versions(:triage_140).id], supervisors.reconfigure([package_versions(:triage_140).id, package_versions(:triage_132).id])
    assert_equal [package_versions(:triage_140).id], restarted
  end

  test "restart kills a live worker and ends the backoff wait" do
    process = Struct.new(:killed) do
      def kill = self.killed = true
    end.new(false)
    supervisor = Runtime::Supervisor.new(package_versions(:triage_140).id, log: Colmena::Log.new(StringIO.new))
    supervisor.instance_variable_set(:@process, process)

    supervisor.restart!

    assert process.killed
    assert supervisor.instance_variable_get(:@wake).pop(timeout: 0), "the next wait ends at once"
  end
end
