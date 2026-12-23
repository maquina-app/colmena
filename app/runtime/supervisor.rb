# frozen_string_literal: true

require "async"
require "async/semaphore"
require "socket"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "../intake/installer"
require_relative "../workers/launch"
require_relative "../workers/egress"
require_relative "worker_connection"

module Runtime
  # Keeps one package version's worker alive: installs its runtime when it is missing or built for
  # another platform (a restored backup, a new Ruby: Intake::Installer#restore), then spawns it
  # through Workers::Launch (with its own
  # Workers::Egress), waits for `ready`, sends `configure` (secrets are decrypted only while
  # building it, and MCP servers are checked again), then pings every PING seconds. A worker that
  # exits or misses two pings is killed; mxc's own waiter thread reaps it, so the scheduler never
  # waits on the pid twice (test/verify/VERIFICATION.md §0.1). After every death the version's
  # running, cancelling and suspended runs become interrupted, and the worker restarts with
  # backoff (1 s, 2, 4 … 60 s; reset after HEALTHY seconds up). #restart! (a binding, or the
  # provider config, MCP server or secret it points at, changed) kills a live worker, or ends the backoff wait, and starts again now.
  class Supervisor
    PING = 15
    BOOT_TIMEOUT = 30
    MAX_BACKOFF = 60
    # Between failed installs: each may download and compile for minutes.
    MAX_INSTALL_BACKOFF = 900
    HEALTHY = 300
    # One install at a time across every supervisor.
    INSTALLS = Async::Semaphore.new(1)

    # Why the worker isn't serving: nil while ready, :starting, :unavailable, :unconfigured or
    # :uninstalled.
    attr_reader :problem, :version_id

    def initialize(version_id, launch: Workers::Launch, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new, ping: PING,
      installer: Intake::Installer.new)
      @version_id = version_id
      @installer = installer
      @launch = launch
      @broadcaster = broadcaster
      @log = log
      @ping = ping
      @problem = :starting
      @wake = Thread::Queue.new
    end

    # The connection the dispatcher sends runs to, nil unless the worker is configured.
    def connection = @problem.nil? ? @connection : nil

    # The shell sandbox the worker reported in its latest pong (kept across restarts), nil before one.
    def shell
      @shell = @connection.shell if @connection&.shell
      @shell
    end

    def run(task)
      backoff = 1
      loop do
        started = clock
        serve(task)
        backoff = 1 if clock - started > HEALTHY
        if @wake.pop(timeout: backoff)
          @wake.clear
          backoff = 1
        else
          backoff = [backoff * 2, (@problem == :uninstalled) ? MAX_INSTALL_BACKOFF : MAX_BACKOFF].min
        end
      end
    end

    # Starts the worker again with what the database says now: a live one is killed (its runs
    # become interrupted through #died!), one waiting in backoff starts at once.
    def restart!
      @wake << true
      @process&.kill
    end

    # After a worker death: only this version's in-worker runs become interrupted.
    def died!(reason)
      @connection = nil
      @problem ||= :starting
      ids = Run.interrupt_for!(PackageVersion.find(@version_id), broadcaster: @broadcaster)
      @log.error("worker.died", package_version_id: @version_id, status: reason.to_s, count: ids.size)
      ids
    end

    private

    # One worker's life, from spawn to death.
    def serve(task)
      version = PackageVersion.find(@version_id)
      return unless install(version)

      Workers::Launch.socket_dir do |socket_dir|
        launch = @launch.new(version.runtime_path, socket_dir:)
        configuration, problem = version.worker_configuration
        return unconfigured(problem) unless configuration

        egress = Workers::Egress.new(launch.egress_path, allow: PackageVersion.egress_hosts(configuration),
          trusted: PackageVersion.provider_hosts(configuration), log: @log)
        broker = task.async { egress.run(it) }
        socket = File.join(socket_dir, "worker.sock")
        process, found = launch.worker(socket)
        return unavailable unless process

        @process = process

        reason = live(task, process, socket, configuration, found, version.limits)
        died!(reason)
      ensure
        @process = nil
        process&.kill
        process&.wait
        broker&.cancel
      end
    rescue => error
      @log.error("worker.supervisor_failed", package_version_id: @version_id, error_class: error.class.name)
      died!(:supervisor_failed) unless @problem == :unconfigured || @problem == :unavailable
    end

    # Whether the version's runtime is ready, after installing it when it isn't. Only the finding's
    # category is logged: Bundler's output can quote anything.
    def install(version)
      return true if Intake::Installer.installed?(version.runtime_path)

      started = clock
      refused = INSTALLS.acquire { @installer.restore(version) }
      return uninstalled(refused.first["category"]) if refused.any?

      @problem = :starting
      @log.info("worker.installed", package_version_id: @version_id, duration_ms: ((clock - started) * 1000).round)
      true
    rescue => error
      uninstalled(error.class.name)
    end

    def live(task, process, socket, configuration, found, limits)
      output = task.async { log_output(process) }
      connection = connect(socket, found, limits, memory: configuration["memory"] == true, outputs: configuration["outputs"] == true)
      return :no_ready unless connection
      # A restart asked for while this worker started: its configuration may be stale.
      return :restarted unless @wake.empty?

      connection.write({"type" => "configure", **configuration})
      @connection = connection
      @problem = nil
      @log.info("worker.started", package_version_id: @version_id, status: found.backend)
      forwarder = task.async { forward(it, connection, limits) }
      pinger = task.async { ping(connection, process) }
      while (message = connection.read)
        connection.handle(message)
      end
      :exited
    rescue WorkerConnection::Closed, SystemCallError, IOError, Async::TimeoutError
      :broken
    ensure
      @problem = :starting
      @connection = nil
      [output, forwarder, pinger].compact.each(&:cancel)
      connection&.close
    end

    # Connects once the worker created its socket, and reads its `ready` line.
    # `memory`: whether the version declares capabilities.memory (Runtime::MemoryBroker); `outputs`:
    # capabilities.outputs (Runtime::OutputBroker).
    def connect(socket, found, limits, memory:, outputs:)
      Async::Task.current.with_timeout(BOOT_TIMEOUT) do
        sleep 0.05 until File.socket?(socket)
        connection = WorkerConnection.new(UNIXSocket.new(socket), version_id: @version_id, concurrency: limits["concurrency"],
          backend: found.backend, broadcaster: @broadcaster, log: @log, memory:, outputs:)
        (connection.read.to_h["type"] == "ready") ? connection : nil
      end
    rescue Async::TimeoutError, SystemCallError
      nil
    end

    # Every PING seconds; two missed pongs kill the worker (the read loop then ends).
    # The log line says how long the worker was silent, and whether this loop woke over a cycle
    # late (host_stalled: something held the reactor, so pongs went unread) or on time (no_pong).
    def ping(connection, process)
      loop do
        asleep = clock
        sleep @ping
        late = clock - asleep - @ping
        connection.write({"type" => "ping"})
        next if connection.silence < 2 * @ping + 1

        @log.error("worker.unresponsive", package_version_id: @version_id, duration_ms: (connection.silence * 1000).round,
          reason: (late > @ping) ? "host_stalled" : "no_pong")
        process.kill
        break
      end
    end

    # What the app asks of this version's worker on "worker:<version_id>": a cancel from a run's
    # page (Run#cancel!), or a resume after a person decided (Decision.record!), each resume in a
    # child task since it waits for the run's result.
    def forward(task, connection, limits)
      queue = @broadcaster.subscribe("worker:#{@version_id}")
      while (message = queue.pop)
        next unless message.is_a?(Hash)

        if message[:cancel] then connection.cancel(message[:cancel])
        elsif message[:resume] then task.async { connection.resume(message[:resume], input: message[:input], timeout: limits["timeout"]) }
        end
      end
    ensure
      @broadcaster.unsubscribe("worker:#{@version_id}", queue) if queue
    end

    # Worker stdout and stderr. A package's output can carry prompts, completions or secrets, so
    # only its size is logged (memory #4561 rule 4 over the spec's per-line logging).
    def log_output(process)
      process.each { |chunk| @log.info("worker.output", package_version_id: @version_id, count: chunk.content.bytesize) }
    end

    def unconfigured(problem)
      @problem = :unconfigured
      @log.error("worker.unconfigured", package_version_id: @version_id, error_message: problem)
    end

    def uninstalled(reason)
      @problem = :uninstalled
      @log.error("worker.install_failed", package_version_id: @version_id, reason:)
      false
    end

    def unavailable
      @problem = :unavailable
      @log.error("worker.unavailable", package_version_id: @version_id)
    end

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
