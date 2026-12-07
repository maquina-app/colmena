# frozen_string_literal: true

require "test_helper"

# Colmena::ShellRunner: every shell command a model runs gets its own sandbox, without network,
# writing only to the run's workspace; where that sandbox can't run, nothing runs.
class ShellRunnerTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_runs_command_with_no_network
    Dir.mktmpdir("shell-runner") do |dir|
      runner = Colmena::ShellRunner.new(workspace: dir, backend: :auto)
      skip "this host can't confine a shell command: #{runner.reason}" unless runner.supported?

      server = TCPServer.new("127.0.0.1", 0)
      connect = "ruby -rsocket -e 'TCPSocket.new(%(127.0.0.1), #{server.addr[1]}).close' && echo connected"
      reached = runner.run("sh", "-c", connect, timeout: 10, network: true)
      written = runner.run("sh", "-c", "echo hola > note.txt && echo $HOME && env | sort", timeout: 10)

      refute_includes reached.stdout, "connected", "a sandboxed command reached a loopback listener"
      refute_equal 0, reached.exit_code
      assert_equal 0, written.exit_code, written.stderr
      assert_equal "hola\n", File.read(File.join(dir, "note.txt"))
      assert_equal File.realpath(dir), written.stdout.lines.first.chomp
      refute_match(/COLMENA_EGRESS/, written.stdout)
      # Only the host side proves it: Bubblewrap mounts a private /tmp for each command, so a
      # write there can succeed (exit 0) and still never reach the host.
      Dir.mktmpdir("shell-runner-outside") do |outside|
        runner.run("sh", "-c", "echo x > #{outside}/escape", timeout: 10)
        refute File.exist?(File.join(outside, "escape")), "a sandboxed command wrote outside its workspace"
      end
    ensure
      server&.close
    end
  end

  def test_output_is_cut_for_the_model
    Dir.mktmpdir("shell-runner") do |dir|
      runner = Colmena::ShellRunner.new(workspace: dir, backend: :auto)
      skip "this host can't confine a shell command: #{runner.reason}" unless runner.supported?

      result = runner.run("sh", "-c", "head -c 200000 /dev/zero | tr '\\0' a", timeout: 10)

      assert_equal 0, result.exit_code, result.stderr
      refute result.timed_out?
      assert_equal Colmena::ShellRunner::OUTPUT_BYTES + Colmena::ShellRunner::TRUNCATED.bytesize, result.stdout.bytesize
      assert result.stdout.end_with?(Colmena::ShellRunner::TRUNCATED)
    end
  end

  def test_unavailable_returns_error
    outbox = Colmena::Worker::Outbox.new
    lines = Lines.new
    outbox.attach(lines)
    run = Colmena::Worker::Run.new("r-shell", outbox:)
    Colmena::ShellRunner.probe = Colmena::ShellRunner::Probe.new(supported: false, backend: :landlock, reason: "no sandbox here")
    sandbox = run.within { Nexo::Sandboxes.resolve(:local) }
    tool = Nexo::Tools::Shell.new(sandbox:, permissions: Nexo::Permissions.new(mode: :auto))

    answer = run.within { tool.execute(command: "touch made.txt") }

    assert_equal({error: "sandbox unavailable"}, answer)
    assert_empty Dir.children(run.workspace), "a command ran without its sandbox"
    assert_equal [{"type" => "shell_unavailable", "run_id" => "r-shell"}], lines.all
  ensure
    Colmena::ShellRunner.probe = nil
    run&.result("done")
  end

  # `sandbox Nexo::Sandboxes::Local.new` when the package loads: built outside any run, it would
  # share Runtime.workspace, so inside a run every call goes to that run's own workspace.
  def test_a_local_built_outside_a_run_uses_each_runs_workspace
    prebuilt = Nexo::Sandboxes::Local.new(cwd: "/", isolation: :none)
    first, second = %w[r-pre-1 r-pre-2].map { Colmena::Worker::Run.new(it, outbox: Colmena::Worker::Outbox.new) }

    first.within { prebuilt.write("note.txt", "uno") }
    second.within { prebuilt.write("note.txt", "dos") }

    # Resolved on both sides: macOS's temp folder, /var/folders, is a symlink into /private/var.
    assert_equal File.realpath(Colmena::Runtime.workspace), File.realpath(prebuilt.cwd), "outside a run it keeps the worker-wide folder"
    assert_equal File.realpath(first.workspace), File.realpath(first.within { prebuilt.cwd })
    assert_equal ["uno", "dos"], [first, second].map { |run| File.read(File.join(run.workspace, "note.txt")) }
    assert_equal ["note.txt"], second.within { prebuilt.files }
    assert_empty Dir.children(Colmena::Runtime.workspace), "nothing written to the shared folder"
    refute first.within { prebuilt.files }.empty?
    if Colmena::ShellRunner.probe.supported?
      assert_equal File.realpath(second.workspace), second.within { prebuilt.shell("pwd", timeout: 10) }[:stdout].chomp
    end
  ensure
    [first, second].compact.each { it.result("done") }
  end

  # Whatever the package declared (isolation :none, its own cwd, readable paths and env).
  def test_every_local_sandbox_is_rooted_at_the_run_workspace_and_confined
    run = Colmena::Worker::Run.new("r-root", outbox: Colmena::Worker::Outbox.new)
    sandbox = run.within { Nexo::Sandboxes.resolve({type: :local, cwd: "/", isolation: :none, readable: [:ruby], env: {"X" => "1"}}) }
    workspace = run.workspace

    assert_equal File.realpath(workspace), File.realpath(sandbox.cwd)
    assert_instance_of Colmena::ShellRunner, sandbox.isolation
    assert_predicate sandbox, :confined?
    run.result("done")
    refute File.exist?(workspace), "the workspace outlived the run"
  end
end
