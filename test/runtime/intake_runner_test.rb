# frozen_string_literal: true

require "test_helper"
require "stringio"

class IntakeRunnerTest < ColmenaTest
  # Inside a reactor the test database has no tables (one :memory: database per fiber), so every
  # query the runner makes here raises: the failure it has to survive.
  test "an error in the loop is logged and the loop goes on" do
    log = StringIO.new
    runner = Runtime::IntakeRunner.new(poll: 0.01, log: Colmena::Log.new(log), sandbox: SandboxProbe.new(SandboxAvailability.ready))

    Sync do |root|
      running = root.async { runner.run(it) }
      sleep 0.2

      assert_predicate running, :running?
      running.cancel
    end

    assert_operator log.string.scan("event=intake.runner_failed error_class=ActiveRecord::StatementInvalid").size, :>, 1
    assert_includes log.string, "event=intake.sandbox_ready"
    assert_equal Runtime::IntakeRunner::Confinement.new(supported: true, backend: "landlock"), runner.confinement
  end

  test "a host that can't run the sandbox is reported on stderr and in the log, without the reason" do
    log = StringIO.new
    runner = Runtime::IntakeRunner.new(poll: 0.01, log: Colmena::Log.new(log), sandbox: SandboxProbe.new(SandboxAvailability.unavailable))

    stderr = capture_stderr do
      Sync do |root|
        running = root.async { runner.run(it) }
        sleep 0.05
        running.cancel
      end
    end

    assert_equal "Colmena intake sandbox unavailable: Landlock is not enabled in this kernel. Boot with lsm=landlock. " \
      "Uploads will be rejected until it works; run bin/colmena doctor.\n", stderr
    assert_includes log.string, "event=intake.sandbox_unavailable"
    refute_includes log.string, "Landlock"
    assert_equal Runtime::IntakeRunner::Confinement.new(supported: false, backend: ""), runner.confinement
  end

  private

  def capture_stderr
    original = $stderr
    $stderr = StringIO.new
    yield
    $stderr.string
  ensure
    $stderr = original
  end
end
