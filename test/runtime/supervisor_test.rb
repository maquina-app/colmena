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

  test "a pong's shell report is kept per worker, and the worker logs a shell with no sandbox" do
    log = StringIO.new
    version = package_versions(:triage_140)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: version.id, log: Colmena::Log.new(log))
    connection.handle({"type" => "pong", "shell" => {"supported" => true, "backend" => "landlock", "reason" => "/srv/colmena"}})
    connection.handle({"type" => "shell_unavailable", "run_id" => "42"})

    assert_equal({supported: true, backend: "landlock"}, connection.shell)
    assert_match(/event=shell.unavailable package_version_id=#{version.id} run_id=42/, log.string)
    connection.handle({"type" => "pong", "shell" => {"supported" => "yes"}})
    assert_equal({supported: true, backend: "landlock"}, connection.shell, "a malformed report is ignored")
  end

  test "two missed pongs kill the worker, logging how long it was silent" do
    log = StringIO.new
    connection = Struct.new(:silence, :sent) { def write(message) = sent << message }.new(1.5, [])
    process = Struct.new(:killed) { def kill = self.killed = true }.new(false)
    supervisor = Runtime::Supervisor.new(package_versions(:triage_140).id, log: Colmena::Log.new(log), ping: 0.01)

    Sync { supervisor.send(:ping, connection, process) }

    assert process.killed
    assert_equal [{"type" => "ping"}], connection.sent
    assert_match(/event=worker.unresponsive package_version_id=\d+ duration_ms=1500 reason=no_pong/, log.string)
  end

  test "a worker error is logged with its message, scrubbed" do
    log = StringIO.new
    version = package_versions(:triage_140)
    connection = Runtime::WorkerConnection.new(StringIO.new, version_id: version.id, log: Colmena::Log.new(log))

    connection.handle({"type" => "error", "message" => "ArgumentError: unknown provider mystery for ana@example.com"})

    assert_includes log.string, %(event=worker.error package_version_id=#{version.id} error_message="ArgumentError: unknown provider mystery for [EMAIL]")
  end

  test "supervisors report the shell sandbox (unsupported wins) and each active version's isolation" do
    fake = Struct.new(:version_id, :shell) { def run(_task) = nil }
    shells = {package_versions(:triage_140).id => {supported: true, backend: "landlock"}}
    task = Struct.new(:tasks) { def async = Struct.new(:cancel).new(nil) }.new
    supervisors = Runtime::Supervisors.new(supervisor: ->(id) { fake.new(id, shells[id]) }, log: Colmena::Log.new(StringIO.new))

    assert_nil supervisors.shell, "nothing pinged yet"
    supervisors.reconcile(task)
    assert_equal({supported: true, backend: "landlock"}, supervisors.shell)
    assert_equal [["support-triage", "1.4.0", nil]], supervisors.isolation.map { [it.name, it.version, it.backend] }
  end

  test "a missing runtime is installed before its worker starts; a failed install is reported and tried again" do
    log = StringIO.new
    version = package_versions(:triage_140)
    installer = Struct.new(:answers) { def restore(_version) = answers.shift.then { it.is_a?(Exception) ? raise(it) : it } }
      .new([[{"category" => "install_failed"}], Errno::ENOSPC.new, []])
    supervisor = Runtime::Supervisor.new(version.id, log: Colmena::Log.new(log), installer:)

    Sync do
      refute supervisor.send(:install, version)
      assert_equal :uninstalled, supervisor.problem
      refute supervisor.send(:install, version)
      assert supervisor.send(:install, version)
    end

    assert_equal :starting, supervisor.problem
    assert_includes log.string, "event=worker.install_failed package_version_id=#{version.id} reason=install_failed"
    assert_includes log.string, "reason=Errno::ENOSPC"
    assert_includes log.string, "event=worker.installed package_version_id=#{version.id}"
  end

  test "versions that can't be configured and ones that can't be installed are named apart" do
    fake = Struct.new(:version_id, :problem) { def run(_task) = nil }
    task = Struct.new(:tasks) { def async = Struct.new(:cancel).new(nil) }.new
    id = package_versions(:triage_140).id
    {unconfigured: [["support-triage 1.4.0"], []], uninstalled: [[], ["support-triage 1.4.0"]]}.each do |problem, named|
      supervisors = Runtime::Supervisors.new(supervisor: ->(version_id) { fake.new(version_id, problem) }, log: Colmena::Log.new(StringIO.new))
      supervisors.reconcile(task)

      assert_equal named, [supervisors.unconfigured, supervisors.uninstalled]
      assert_equal((problem == :unconfigured) ? [id] : [], supervisors.unconfigured_ids)
    end
  end
end
