# frozen_string_literal: true

require "mxc"
require "rbconfig"
require "socket"

module Colmena
  # Runs each shell command a model asks for in its own mxc sandbox, nested inside the worker's
  # (Workers::Sandbox on the host). Answers ruby_llm 2.2.3's sandbox contract (`supported?`,
  # `reason`, `run`), which Nexo::Sandboxes::Local calls for every confined command
  # (Worker::Hooks::LocalSandbox forces it onto every Local sandbox a package resolves).
  #
  # The policy is fixed and ignores what the caller asks for: no network (a `network:` argument
  # is never widened), read the Ruby toolchain and the run's workspace, write only the workspace,
  # environment PATH, LANG and HOME (the workspace), so no COLMENA_EGRESS: a command can't reach
  # the egress broker. 30 s unless asked, at most 120 s, with as much CPU time and (on Linux)
  # MEMORY per process. What goes back to the model is cut to OUTPUT_BYTES per stream.
  #
  # Pinned to one backend: COLMENA_SHELL_BACKEND (the backend the host proved for the worker), or
  # what this process's probe proved; never `:auto` per call. Loaded only in colmena-worker: mxc
  # reaches it through Workers::Launch::WORKER's -I, not the package's bundle.
  class ShellRunner
    DEFAULT_TIMEOUT = 30
    MAX_TIMEOUT = 120
    PROBE_TIMEOUT = 10
    MEMORY = RUBY_PLATFORM.include?("linux") ? {memory: 512 * 1024**2} : {}
    OUTPUT_BYTES = 64 * 1024
    TRUNCATED = "\n[output cut at 64 KiB]"
    # Exit status of the network probe when its connection was refused.
    REFUSED = 3

    # The probe's answer: whether commands can run confined, on which backend, and why not
    # (operators only: it can name server paths).
    Probe = Data.define(:supported, :backend, :reason) do
      def supported? = supported

      def to_h = {supported:, backend: backend.to_s}
    end

    # What Nexo::Sandboxes::Local reads from a confined command, each stream cut to OUTPUT_BYTES.
    Output = Data.define(:stdout, :stderr, :exit_code, :timed_out) do
      def self.from(result)
        new(stdout: cut(result.stdout), stderr: cut(result.stderr), exit_code: result.exit_code, timed_out: result.timed_out?)
      end

      def self.cut(text)
        text = text.to_s
        (text.bytesize > OUTPUT_BYTES) ? text.byteslice(0, OUTPUT_BYTES).scrub("") + TRUNCATED : text
      end

      def timed_out? = timed_out
    end

    class << self
      # The Ruby running this worker, with its standard library and gems.
      def toolchain
        [RbConfig::CONFIG["prefix"], *Gem.path].compact.select { File.exist?(it) }.map { File.realpath(it) }.uniq
      end

      # This process's probe, made once: a host fixed after the worker started needs a restart.
      def probe(env: ENV) = @probe ||= new(workspace: nil, env:).probe

      # Sets (or with nil, forgets) this process's probe.
      attr_writer :probe
    end

    attr_reader :workspace

    # workspace: the run's own directory (read and write); nil only to probe.
    def initialize(workspace:, env: ENV, backend: nil)
      @workspace = workspace && File.realpath(workspace)
      @env = env
      @backend = backend
    end

    def supported? = found.supported?

    def reason = found.reason

    def backend = found.backend

    # Runs command in a fresh sandbox. Every keyword but timeout is ignored: the policy is fixed.
    def run(*command, timeout: nil, readable: [], writable: [], denied: [], directory: nil, env: {}, network: nil, &)
      raise MXC::UnsupportedError, "the shell sandbox is unavailable" unless supported?

      Output.from(policy(backend, timeout).run(*command, &))
    end

    # Whether a command confined on this host's backend runs and can't reach TCP. Probed live: a
    # loopback listener the command must fail to reach (anything but a refused connection is an
    # escape). Where this process can't listen at all, its own sandbox already has no TCP, and a
    # nested sandbox only narrows it.
    def probe
      chosen = (@backend || @env["COLMENA_SHELL_BACKEND"]).to_s
      availability = MXC::Sandbox.new(backend: chosen.empty? ? :auto : chosen.to_sym).availability
      return Probe.new(supported: false, backend: availability.runs_on, reason: availability.reason) unless availability.supported?

      backend = availability.runs_on
      return Probe.new(supported: false, backend:, reason: "A shell command reached the network") if escapes?(backend)

      Probe.new(supported: true, backend:, reason: nil)
    rescue MXC::Error, SystemCallError => e
      Probe.new(supported: false, backend: chosen.to_s, reason: e.class.name)
    end

    private

    def found = @found ||= @backend ? probe : self.class.probe(env: @env)

    def policy(backend, timeout)
      seconds = (timeout || DEFAULT_TIMEOUT).to_i.clamp(1, MAX_TIMEOUT)
      MXC::Sandbox.new(backend:).with_readable(*self.class.toolchain, workspace).with_writable(workspace)
        .with_directory(workspace).with_env(child_env).with_network(false).with_timeout(seconds)
        .with_limits(cpu_time: seconds, **MEMORY)
    end

    def child_env = @env.to_h.slice("PATH", "LANG").merge("HOME" => workspace)

    def escapes?(backend)
      server = begin
        TCPServer.new("127.0.0.1", 0)
      rescue SystemCallError
        return false
      end
      script = "require 'socket'; begin; TCPSocket.new('127.0.0.1', #{server.addr[1]}).close; rescue SystemCallError; exit #{REFUSED}; end"
      result = MXC::Sandbox.new(backend:).with_readable(*self.class.toolchain).with_network(false).with_timeout(PROBE_TIMEOUT)
        .with_env(@env.to_h.slice("PATH", "LANG")).run(RbConfig.ruby, "-e", script)
      result.exit_code != REFUSED
    ensure
      server&.close
    end
  end
end
