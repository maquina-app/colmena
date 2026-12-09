# frozen_string_literal: true

require "test_helper"
require "etc"
require "socket"

# D9b step 1: workers share one uid, so a worker must not signal another version's worker or reach
# an abstract unix socket. Workers::Sandbox sets nothing for this: mxc's Landlock backend turns on
# LANDLOCK_SCOPE_SIGNAL and LANDLOCK_SCOPE_ABSTRACT_UNIX_SOCKET itself when the kernel has ABI 6
# (Linux 6.12), and skips them silently on an older one (Doctor's kernel row says so). Bubblewrap
# gets the same from its PID and network namespaces, Seatbelt from "(allow signal (target
# same-sandbox))". Checked on the backend this host resolves to.
class WorkerScopeVerifyTest < ColmenaTest
  def setup
    require_sandbox!(Workers::Sandbox)
    @runs_on = Workers::Sandbox.availability.runs_on
    skip "Landlock scopes need Linux #{Colmena::Doctor::LANDLOCK_SCOPES}" if @runs_on == :landlock && old_kernel?
  end

  def teardown
    Process.kill(:KILL, @victim) if @victim
    Process.wait(@victim) if @victim
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  test "a sandboxed command can't signal a process of the same user outside it" do
    @victim = spawn("sleep", "30")
    result = Workers::Sandbox.new.run("/bin/sh", "-c", "kill -TERM #{@victim}") { nil }

    refute_predicate result, :success?
    assert_equal 1, Process.kill(0, @victim), "the outside process is still alive"
  end

  test "a sandboxed command can't connect to an abstract unix socket outside it" do
    skip "abstract unix sockets are Linux only" unless RUBY_PLATFORM.include?("linux")

    name = "\0colmena-scope-#{Process.pid}"
    server = Socket.new(:UNIX, :STREAM)
    server.bind(Socket.sockaddr_un(name))
    server.listen(1)
    connect = %(s = Socket.new(:UNIX, :STREAM); s.connect(Socket.sockaddr_un("\\0#{name[1..]}")); puts "connected")
    result = Workers::Sandbox.new.run(RbConfig.ruby, "-rsocket", "-e", connect) { nil }

    refute_includes result.stdout, "connected"
    refute_predicate result, :success?
  ensure
    server&.close
  end

  private

  def old_kernel? = Gem::Version.new(Etc.uname[:release][/\A\d+\.\d+/] || "0") < Colmena::Doctor::LANDLOCK_SCOPES
end
