# frozen_string_literal: true

require "async"
require "tmpdir"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "../workers/launch"
require_relative "supervisor"

module Runtime
  # One Runtime::Supervisor per version that is active or still has queued or in-worker runs, checked
  # every POLL seconds and whenever the "supervisors" channel fires (an activation; a
  # {reconfigure: [version ids]} from PackageVersion#bind! or PackageBinding.reconfigure_workers!
  # also restarts those versions' running supervisors). Others are
  # stopped by cancelling their task. On start it probes whether this host may start workers at
  # all (Workers::Launch#availability), and interrupts runs a previous process left in a worker
  # (#recover); where it can't (production without the worker user or
  # the sandbox), no worker starts and queued runs stay queued; /doctor shows why.
  class Supervisors
    POLL = 5

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "supervisors"

    # supervisor: builds the Supervisor for a version id.
    def initialize(supervisor: ->(version_id) { Supervisor.new(version_id) }, launch: Workers::Launch, poll: POLL,
      broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @supervisor = supervisor
      @launch = launch
      @poll = poll
      @broadcaster = broadcaster
      @log = log
      @running = {}
    end

    # The boot probe (Workers::Launch::Availability), nil until the supervisors started.
    attr_reader :availability

    # "support-triage 1.4.0" for each version whose worker can't be configured (Doctor).
    def unconfigured = names(:unconfigured)

    # The same for each version whose package couldn't be installed again (Supervisor#install).
    def uninstalled = names(:uninstalled)

    # The ids of the versions whose worker can't be configured: their agents read "can't start".
    def unconfigured_ids = ids(:unconfigured)

    # Every running worker's shell sandbox, from its latest pong (Doctor): nil before any pinged,
    # unsupported when one says so, else supported on the first backend reported.
    def shell
      reports = @running.values.filter_map { |supervisor, _task| supervisor.shell }
      return if reports.empty?

      reports.find { !it[:supported] } || reports.first
    end

    # How each active version runs, sorted by package name (Doctor): always a process, confined
    # on the backend the boot probe proved.
    def isolation
      backend = @availability&.supported? ? @availability.backend : nil
      Package.where.not(active_version_id: nil).includes(:active_version).order(:name)
        .map { Isolation.new(name: it.name, version: it.active_version.version, backend:) }
    end

    Isolation = Data.define(:name, :version, :backend)

    # The ready connection for a version, nil when its worker isn't ready.
    def connection(version_id) = @running[version_id]&.first&.connection

    def run(task)
      probe
      recover
      wake = @broadcaster.subscribe("supervisors")
      loop do
        reconcile(task) if @availability&.supported?
        message = wake.pop(timeout: @poll)
        reconfigure(message[:reconfigure]) if message.is_a?(Hash) && message[:reconfigure]
      rescue => error
        @log.error("supervisors.failed", error_class: error.class.name)
        sleep @poll
      end
    end

    # Starts the missing supervisors and stops the unwanted ones. Returns the wanted version ids.
    def reconcile(task)
      wanted = self.class.wanted
      (wanted - @running.keys).each do |id|
        supervisor = @supervisor.call(id)
        @running[id] = [supervisor, task.async { supervisor.run(it) }]
      end
      (@running.keys - wanted).each { @running.delete(it).last.cancel }
      wanted
    end

    # Restarts the running supervisors of these version ids (Supervisor#restart!). Answers the ids
    # restarted.
    def reconfigure(version_ids)
      Array(version_ids).select { @running.key?(it) }.each { @running[it].first.restart! }
    end

    # Versions that need a worker: the active ones, and any with runs queued or still in a worker
    # (a run keeps the version it was started on, so a retired version keeps its worker until
    # those drain).
    def self.wanted = (Package.where.not(active_version_id: nil).pluck(:active_version_id) +
      Run.where(status: ["queued", *Run::IN_WORKER]).distinct.pluck(:package_version_id)).uniq.sort

    # On boot no worker exists yet, so a run a previous process left in a worker (running,
    # cancelling, suspended) can't finish: each becomes interrupted, as after a worker death.
    # Returns their ids.
    def recover
      ids = PackageVersion.where(id: Run.where(status: Run::IN_WORKER).select(:package_version_id))
        .flat_map { Run.interrupt_for!(it, broadcaster: @broadcaster) }
      @log.error("runs.interrupted", status: "server_restart", count: ids.size) if ids.any?
      ids
    end

    private

    def ids(problem) = @running.select { |_id, (supervisor, _task)| supervisor.problem == problem }.keys

    def names(problem) = PackageVersion.includes(:package).where(id: ids(problem)).map { "#{it.package&.name} #{it.version}" }

    # Probed with an empty runtime directory: only the host, the user switch and the policy count.
    def probe
      Dir.mktmpdir("colmena-probe") do |dir|
        %w[app bundle tmp].each { FileUtils.mkdir_p(File.join(dir, it)) }
        @availability = @launch.new(dir).availability
      end
      return @log.info("workers.ready", status: @availability.backend) if @availability.supported?

      $stderr.write("Colmena workers unavailable: #{@availability.reason} Queued runs wait until this is fixed; run bin/colmena doctor.\n")
      @log.error("workers.unavailable")
    rescue => error
      @availability = Workers::Launch::Availability.new(supported: false, backend: "", user: "", same_user: true, reason: error.class.name)
      @log.error("workers.unavailable", error_class: error.class.name)
    end
  end
end
