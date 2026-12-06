# frozen_string_literal: true

require "test_helper"
require "async"
require "tmpdir"

# Group 0 for the intake sandbox (see VERIFICATION.md, 0.5): mxc runs inside the Falcon reactor
# without stalling other fibers, a timeout stops everything the command started, and a
# single-file readable grant works on the backend this host resolves to.
class SandboxVerifyTest < ColmenaTest
  def setup = require_sandbox!

  test "a sandboxed command lets other fibers run" do
    ticks = 0
    result = nil

    Sync do |task|
      ticker = task.async do
        loop do
          ticks += 1
          sleep 0.02
        end
      end
      result = Intake::Sandbox.new.run("sleep", "0.5") { nil }
      ticker.cancel
    end

    assert_predicate result, :success?
    assert_operator ticks, :>=, 10, "the ticker fiber stalled while the sandbox ran"
  end

  # The grandchild proves it's alive by appending to a file: a pid read from inside the sandbox
  # means nothing outside it on Bubblewrap, which gives the command its own PID namespace.
  test "a timeout stops the command and the grandchild it started" do
    Dir.mktmpdir("sandbox-verify") do |dir|
      home = File.realpath(dir)
      beat = File.join(home, "beat")
      script = "(while :; do echo x >> #{beat}; sleep 0.05; done) & sleep 30"
      sandbox = Intake::Sandbox.new(writable: home, directory: home, timeout: 1)

      result = sandbox.run("sh", "-c", script) { nil }
      sleep 0.3
      stopped_at = File.size(beat)
      sleep 0.5

      assert_predicate result, :timed_out?
      assert_operator stopped_at, :>, 0, "the grandchild never ran"
      assert_equal stopped_at, File.size(beat), "the grandchild kept running after the timeout"
    end
  end

  test "a single file is readable and its neighbours are not" do
    Dir.mktmpdir("sandbox-verify") do |dir|
      granted = File.join(File.realpath(dir), "granted.txt")
      other = File.join(File.realpath(dir), "other.txt")
      File.write(granted, "yes")
      File.write(other, "no")

      result = Intake::Sandbox.new(readable: granted).run("sh", "-c", "cat #{granted}; echo; cat #{other} || echo refused")

      assert_equal "yes", result.stdout.lines.first.chomp
      assert_equal "refused", result.stdout.lines.last.chomp
    end
  end
end
