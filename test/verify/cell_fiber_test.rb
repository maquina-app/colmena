# frozen_string_literal: true

require "test_helper"
require "async"
require "tmpdir"

# Group 0.1 (see VERIFICATION.md): a worker child process spawned from inside the
# Falcon reactor must not block other fibers while it runs, must be killable when a
# task timeout fires, and must accept the isolation options we spawn it with.
class CellFiberTest < ColmenaTest
  RUBY = RbConfig.ruby

  test "Process.wait2 on a child yields the reactor to other fibers" do
    ticks = 0
    status = nil
    output = nil

    Sync do |task|
      ticker = task.async do
        loop do
          ticks += 1
          sleep 0.02
        end
      end

      reader, writer = IO.pipe
      pid = Process.spawn(RUBY, "-e", "sleep 0.5; print :done", out: writer)
      writer.close
      output = reader.read
      reader.close
      _, status = Process.wait2(pid)
      ticker.cancel
    end

    assert_equal "done", output
    assert_predicate status, :success?
    assert_operator ticks, :>=, 10, "the ticker fiber stalled while the child ran"
  end

  test "Process.wait alone (no pipe read) also yields" do
    ticks = 0

    Sync do |task|
      ticker = task.async do
        loop do
          ticks += 1
          sleep 0.02
        end
      end

      pid = Process.spawn(RUBY, "-e", "sleep 0.5")
      Process.wait(pid)
      ticker.cancel
    end

    assert_operator ticks, :>=, 10, "Process.wait blocked the reactor"
  end

  # io-event 1.22.3 (EPoll) keys its descriptor cache by the pid Integer: a second
  # scheduler-aware wait on the same pid after an interrupted one usually reuses the closed
  # pidfd's number, skips EPOLL_CTL_ADD and never wakes. Reap a killed child by polling.
  def reap(pid)
    loop do
      reaped = Process.wait2(pid, Process::WNOHANG)
      return reaped.last if reaped
      sleep 0.01
    end
  end

  test "with_timeout interrupts the wait and the child can be killed" do
    pid = nil
    timed_out = false
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    status = nil

    Sync do |task|
      pid = Process.spawn("sleep", "30")
      begin
        task.with_timeout(0.3) { Process.wait(pid) }
      rescue Async::TimeoutError
        timed_out = true
        Process.kill("KILL", pid)
        status = task.with_timeout(2) { reap(pid) }
      end
    end

    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert timed_out
    assert_equal "KILL", Signal.signame(status.termsig)
    assert_operator elapsed, :<, 2
  end

  test "spawn accepts the isolation options the worker uses" do
    skip "reads /proc and sets an address-space limit: Linux only" unless File.exist?("/proc/self/environ")

    Dir.mktmpdir do |dir|
      reader, writer = IO.pipe
      env = {"PATH" => "/usr/bin:/bin", "COLMENA_CELL" => "1"}
      # The kernel-level environment, not ENV: mise's site_ruby/rubygems_plugin.rb sets
      # PKG_CONFIG_PATH in ENV while Ruby boots.
      script = <<~'RUBY'
        keys = File.read("/proc/self/environ").split("\0").map { |pair| pair.split("=", 2).first }
        print [Dir.pwd, keys.sort.join(","), *%i[CPU AS NOFILE].map { |limit| Process.getrlimit(limit).first }].join("|")
      RUBY
      pid = Process.spawn(env, RUBY, "-e", script,
        unsetenv_others: true, chdir: dir, out: writer,
        rlimit_cpu: 60, rlimit_as: 1024**3, rlimit_nofile: 256)
      writer.close
      output = reader.read
      reader.close
      _, status = Process.wait2(pid)

      assert_predicate status, :success?
      pwd, keys, cpu, as, nofile = output.split("|")
      assert_equal File.realpath(dir), File.realpath(pwd)
      assert_equal %w[COLMENA_CELL PATH], keys.split(",")
      assert_equal "60", cpu
      assert_equal (1024**3).to_s, as
      assert_equal "256", nofile
    end
  end
end
