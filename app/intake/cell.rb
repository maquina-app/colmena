# frozen_string_literal: true

require "async"
require "json"
require "rbconfig"
require "tmpdir"

module Intake
  # Unpacks and lints a stored package in a child process, never in the web process: runs
  # `nexo-pack intake <path>` in nexo_pack's own bundle with a scrubbed environment, rlimits, a
  # fresh temp dir outside the app tree as its working directory, home and TMPDIR, and a wall clock.
  # No network isolation and the app's Unix user until a Hot Cell replaces this class.
  class Cell
    Result = Data.define(:manifest, :findings)

    TIMEOUT = 120
    OUTPUT_BYTES = 2 * 1024**2
    # macOS refuses an address-space limit (Errno::EINVAL from setrlimit), so development on a Mac
    # runs without one; Linux, where Colmena is deployed, always sets it.
    MEMORY_LIMIT = RbConfig::CONFIG["host_os"].include?("darwin") ? {} : {rlimit_as: 1024**3}
    LIMITS = {rlimit_cpu: 60, rlimit_nofile: 256, **MEMORY_LIMIT}.freeze
    # Everything else is dropped (unsetenv_others): no COLMENA_KEY, no session secret.
    PASSED_ENV = %w[PATH LANG BUNDLE_PATH GEM_HOME GEM_PATH].freeze
    GEMFILE = Colmena.root.join("gems/nexo_pack/Gemfile").to_s
    COMMAND = [RbConfig.ruby, "-rbundler/setup", Colmena.root.join("gems/nexo_pack/exe/nexo-pack").to_s, "intake"].freeze
    REAP_TIMEOUT = 5

    def initialize(command: COMMAND, gemfile: GEMFILE, timeout: TIMEOUT, env: ENV)
      @command = command
      @gemfile = gemfile
      @timeout = timeout
      @env = env
    end

    # {manifest:, findings: [Hash]} from the cell's JSON, or a nil manifest and one blocking s0
    # finding when it timed out, wrote too much or answered something else.
    def call(path)
      Dir.mktmpdir("colmena-cell") do |home|
        output = run(path.to_s, home)
        output.is_a?(Result) ? output : parse(output)
      end
    end

    private

    def run(path, home)
      reader, writer = IO.pipe
      pid = Process.spawn(child_env(home), *@command, path, in: File::NULL, out: writer, err: File::NULL,
        chdir: home, unsetenv_others: true, pgroup: true, **LIMITS)
      writer.close
      Sync do |task|
        task.with_timeout(@timeout) do
          output = reader.read(OUTPUT_BYTES + 1).to_s
          next failure("cell_output", "The cell wrote more than #{OUTPUT_BYTES} bytes") if output.bytesize > OUTPUT_BYTES

          _, status = Process.wait2(pid)
          pid = nil
          status.success? ? output : failure("cell_failed", "nexo-pack intake exited with #{status.exitstatus.inspect}")
        end
      rescue Async::TimeoutError
        failure("cell_timeout", "The cell ran for more than #{@timeout} seconds")
      end
    ensure
      reader&.close
      writer&.close unless writer&.closed?
      reap(pid) if pid
    end

    # Kills a child still running (timeout, too much output) with anything it started (it leads
    # its own process group) and collects it by polling: waiting on the same pid through the
    # scheduler a second time can hang (io-event 1.22, test/verify).
    def reap(pid)
      Process.kill(:KILL, -pid)
      Sync do |task|
        task.with_timeout(REAP_TIMEOUT) do
          sleep 0.01 until Process.wait2(pid, Process::WNOHANG)
        end
      rescue Async::TimeoutError
        nil
      end
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end

    # TMPDIR is the cell's home, so what a killed child leaves unpacked goes away with it.
    def child_env(home)
      @env.to_h.slice(*PASSED_ENV).merge("HOME" => home, "TMPDIR" => home, "BUNDLE_GEMFILE" => @gemfile)
    end

    def parse(output)
      result = JSON.parse(output)
      manifest = result["manifest"]
      findings = result["findings"]
      valid = findings.is_a?(Array) && (manifest.nil? || manifest.is_a?(Hash))
      return failure("cell_failed", "The cell's answer has no findings list") unless valid

      Result.new(manifest:, findings: findings.grep(Hash))
    rescue JSON::ParserError
      failure("cell_failed", "The cell's answer is not JSON")
    end

    def failure(category, message)
      Result.new(manifest: nil, findings: [{"stage" => "s0", "category" => category, "severity" => "high", "path" => ".", "message" => message}])
    end
  end
end
