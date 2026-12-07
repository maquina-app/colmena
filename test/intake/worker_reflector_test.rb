# frozen_string_literal: true

require "test_helper"

class WorkerReflectorTest < ColmenaTest
  # A worker that never opens its socket and, once stopped, shows what it wrote on stdout.
  Process = Struct.new(:stdout, :killed) do
    def kill = self.killed = true

    def wait = Struct.new(:stdout).new(stdout)
  end

  def launch_for(process)
    Class.new do
      define_method(:initialize) { |*, **| nil }
      define_method(:worker) { |*, **| [process, nil] }
    end
  end

  test "a worker that refused to boot is reported with its own refusal" do
    refusal = %({"type":"error","message":"the package bundle can't be loaded (Bundler::GemNotFound: Could not find json-9.9.9)"}\n)
    process = Process.new(refusal, false)

    error = assert_raises(Intake::Reflector::Error) do
      Intake::WorkerReflector.new(launch: launch_for(process), boot_timeout: 0.1).call(package_versions(:triage_150))
    end

    assert_equal "the package bundle can't be loaded (Bundler::GemNotFound: Could not find json-9.9.9)", error.message
    assert process.killed
  end

  test "without a refusal the reason is the boot timeout" do
    error = assert_raises(Intake::Reflector::Error) do
      Intake::WorkerReflector.new(launch: launch_for(Process.new("", false)), boot_timeout: 0.1).call(package_versions(:triage_150))
    end

    assert_equal "the worker didn't start within 0.1 seconds", error.message
  end
end
