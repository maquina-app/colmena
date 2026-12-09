# frozen_string_literal: true

require "async"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "supervisors"

module Runtime
  # Moves queued runs to their version's worker. Wakes on the "dispatcher" channel (Run.start!)
  # or every POLL seconds; reads up to BATCH queued runs, oldest first. A run whose worker is
  # ready and has a free slot is claimed with Run.claim (a conditional UPDATE, so it runs once)
  # and executed in a child task; any other run stays queued. An error is logged
  # (dispatcher.failed) and the loop goes on.
  class Dispatcher
    POLL = 5
    BATCH = 20

    # What execute needs, read before any socket call. `pii`: [[value, kind]] at the input fields
    # the version declares as personal data (PackageVersion::PersonalData).
    Claimed = Data.define(:id, :connection, :payload, :timeout, :trusted, :approvals, :pii)

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "dispatcher"

    def initialize(supervisors: Supervisors.default, poll: POLL, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @supervisors = supervisors
      @poll = poll
      @broadcaster = broadcaster
      @log = log
    end

    def run(task)
      wake = @broadcaster.subscribe("dispatcher")
      loop do
        tick.each { |claimed| task.async { execute(claimed) } }
        wake.pop(timeout: @poll)
      rescue => error
        @log.error("dispatcher.failed", error_class: error.class.name)
        sleep @poll
      end
    end

    # Claims what can run now and returns it (Claimed). Database work only: no socket call. Only
    # versions with a ready worker and a free slot are read, so runs that must stay queued (a
    # busy or unready version) never fill the batch ahead of another version's.
    def tick
      ready = Run.queued.distinct.pluck(:package_version_id).select { @supervisors.connection(it)&.free? }
      return [] if ready.empty?

      Run.queued.where(package_version_id: ready).order(:id).limit(BATCH).pluck(:id, :package_version_id).filter_map do |id, version_id|
        connection = @supervisors.connection(version_id)
        next unless connection&.free?
        next unless Run.claim(id, sandbox_backend: connection.backend, broadcaster: @broadcaster)

        connection.reserve(id)
        run = Run.includes(:package_version).find(id)
        @log.info("run.claimed", run_id: id, package_version_id: version_id)
        # Untrusted input never starts with standing approvals: every write asks (decisions.md).
        Claimed.new(id:, connection:, payload: run.payload, timeout: run.package_version.limits["timeout"], trusted: run.trusted_input,
          approvals: run.trusted_input ? StandingApproval.approvals_for(run.package_id) : {},
          pii: run.package_version.personal_data.values(run.payload, log: @log))
      end
    end

    def execute(claimed)
      claimed.connection.execute(claimed.id, payload: claimed.payload, timeout: claimed.timeout, trusted: claimed.trusted, approvals: claimed.approvals,
        pii: claimed.pii)
    end
  end
end
