# frozen_string_literal: true

require "json"
require "rbconfig"
require "tmpdir"

module Intake
  # Unpacks and lints a stored package in a child process, never in the web process: runs
  # `nexo-pack intake <path>` in nexo_pack's own bundle inside Intake::Sandbox (app/intake/sandbox.rb,
  # which requires this file), with a scrubbed environment and a fresh temp dir outside the app
  # tree as its working directory, home and TMPDIR. The sandbox reads only the toolchain and the
  # one package file, writes only that temp dir, has no TCP, and is stopped with everything
  # it started after TIMEOUT. A host that can't run the sandbox never runs intake at all: the
  # version gets one s0 sandbox_unavailable finding. Still the app's Unix user (memory #4567).
  class Cell
    Result = Data.define(:manifest, :findings)

    # Raised from mxc's output block to stop a child that writes too much.
    class TooMuchOutput < StandardError; end

    TIMEOUT = 120
    OUTPUT_BYTES = 2 * 1024**2
    # Everything else is dropped (the sandbox starts from an empty env): no COLMENA_KEY, no session secret.
    PASSED_ENV = %w[PATH LANG BUNDLE_PATH GEM_HOME GEM_PATH].freeze
    GEMFILE = Colmena.root.join("gems/nexo_pack/Gemfile").to_s
    NEXO_PACK = [RbConfig.ruby, "-rbundler/setup", Colmena.root.join("gems/nexo_pack/exe/nexo-pack").to_s].freeze
    COMMAND = [*NEXO_PACK, "intake"].freeze
    UNPACK_COMMAND = [*NEXO_PACK, "unpack"].freeze
    # mxc has no open-files limit: every command starts through this, which sets one and execs it.
    FILE_LIMIT = [RbConfig.ruby, "-e", "Process.setrlimit(:NOFILE, 256); exec(*ARGV)"].freeze
    # The server may hold CAP_SETUID/CAP_SETGID/CAP_KILL as ambient capabilities (the Dockerfile's CMD, for
    # Workers::Launch); a child inherits them unless the inheritable set is cleared first.
    SETPRIV = "/usr/bin/setpriv"
    DROP_CAPS = File.executable?(SETPRIV) ? [SETPRIV, "--inh-caps=-all", "--"].freeze : [].freeze
    UNAVAILABLE = "Intake's sandbox can't run on this server; an operator must fix it (bin/colmena doctor)"

    # sandbox: a class built like MXC::Sandbox.new(readable:, writable:, directory:, env:, timeout:,
    # backend:) whose instances answer #availability and #run.
    def initialize(command: COMMAND, unpack_command: UNPACK_COMMAND, gemfile: GEMFILE, timeout: TIMEOUT, env: ENV, sandbox: Sandbox)
      @command = command
      @unpack_command = unpack_command
      @gemfile = gemfile
      @timeout = timeout
      @env = env
      @sandbox = sandbox
    end

    # {manifest:, findings: [Hash]} from the cell's JSON, or a nil manifest and one blocking s0
    # finding when the sandbox can't run, or the cell timed out, wrote too much or answered something else.
    def call(path)
      Dir.mktmpdir("colmena-cell") do |home|
        output = run(path.to_s, File.realpath(home))
        output.is_a?(Result) ? output : parse(output)
      end
    end

    # The installer's unpack: `nexo-pack unpack <path> <into>`, with `into` (an existing, empty
    # directory) writable too. The refusal findings, [] when unpacked, or one s0 finding when
    # the cell couldn't run.
    def unpack(path, into:)
      Dir.mktmpdir("colmena-cell") do |home|
        into = File.realpath(into)
        output = run(path.to_s, File.realpath(home), command: [*@unpack_command, path.to_s, into], writable: [into])
        next output.findings if output.is_a?(Result)

        findings = JSON.parse(output)["findings"]
        findings.is_a?(Array) ? findings.grep(Hash) : failure("cell_failed", "The cell's answer has no findings list").findings
      rescue JSON::ParserError
        failure("cell_failed", "The cell's answer is not JSON").findings
      end
    end

    private

    # mxc's reason is never part of the finding: it can name server paths.
    def run(path, home, command: [*@command, path], writable: [])
      proven = confine(path, home, writable:).availability
      return failure("sandbox_unavailable", UNAVAILABLE) unless proven.supported?

      # On the backend availability proved: :auto could fall back to another one for this run.
      sandbox = confine(path, home, writable:, backend: proven.runs_on)

      output = +""
      written = 0
      result = sandbox.run(*DROP_CAPS, *FILE_LIMIT, *command) do |chunk|
        written += chunk.content.bytesize
        raise TooMuchOutput if written > OUTPUT_BYTES

        output << chunk.content if chunk.stdout?
      end
      outcome(result, output)
    rescue TooMuchOutput
      failure("cell_output", "The cell wrote more than #{OUTPUT_BYTES} bytes")
    rescue MXC::Error
      failure("sandbox_unavailable", UNAVAILABLE)
    end

    # The per-call policy: the one package file (when it exists: Landlock refuses a missing path)
    # read-only, and the scratch home writable and as the working directory.
    def confine(path, home, writable: [], backend: :auto)
      readable = File.file?(path) ? [File.realpath(path)] : []
      @sandbox.new(readable:, writable: [home, *writable], directory: home, env: child_env(home), timeout: @timeout, backend:)
    end

    def outcome(result, output)
      if result.timed_out?
        failure("cell_timeout", "The cell ran for more than #{@timeout} seconds")
      elsif result.limit_exceeded
        failure("cell_failed", "nexo-pack intake ran out of #{result.limit_exceeded.to_s.tr("_", " ")}")
      elsif !result.success?
        failure("cell_failed", "nexo-pack intake exited with #{result.exit_code.inspect}")
      else
        output
      end
    end

    # TMPDIR is the cell's home, so what a stopped child leaves unpacked goes away with it.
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
