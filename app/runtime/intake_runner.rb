# frozen_string_literal: true

require "async"
require "async/notification"
require "async/semaphore"
require_relative "../../lib/colmena/doctor"
require_relative "../../lib/colmena/log"
require_relative "../intake/pipeline"

module Runtime
  # Runs intake for uploaded package versions, one at a time, as a child of the server's reactor.
  # Wakes when an upload calls wake! or every POLL seconds; claims a version with a conditional
  # UPDATE so it runs once. Versions left `checking` by a stopped server start over on boot. An
  # error in the loop (a locked database) is logged and the loop goes on: nothing restarts it.
  # On start it says whether this host can run Intake::Sandbox; where it can't, versions still
  # get claimed and end rejected with s0 sandbox_unavailable (Intake::Cell fails closed).
  class IntakeRunner
    POLL = 5
    # What the boot probe found, for /doctor: whether intake runs confined and on which backend.
    # Never mxc's reason, which can name server paths (bin/colmena doctor shows it).
    Confinement = Data.define(:supported, :backend)

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    # Called after an upload; a no-op while nothing waits (tests, a request outside the server).
    def self.wake! = default.wake!

    def self.to_s = "intake runner"

    def initialize(pipeline: ->(version) { Intake::Pipeline.new(version).call }, poll: POLL, log: Colmena::Log.new,
      sandbox: Intake::Sandbox)
      @pipeline = pipeline
      @poll = poll
      @log = log
      @sandbox = sandbox
      @notification = Async::Notification.new
      @semaphore = Async::Semaphore.new(1)
    end

    def wake! = @notification.signal

    # The boot probe's Confinement, or nil until the runner has started.
    attr_reader :confinement

    def run(task)
      probe_sandbox
      restarted = false
      loop do
        restarted ||= restart
        claim_all(task)
        task.with_timeout(@poll) { @notification.wait }
      rescue Async::TimeoutError
        next
      rescue => error
        @log.error("intake.runner_failed", error_class: error.class.name)
        sleep @poll
      end
    end

    # Versions a stopped server left `checking` go back to uploaded, before anything is claimed.
    def restart
      count = PackageVersion.checking.update_all(status: "uploaded")
      @log.info("intake.restarted", count:) if count.positive?
      true
    end

    # Claims every uploaded version and queues it behind the semaphore. Returns the child tasks.
    def claim_all(task)
      PackageVersion.uploaded.order(:id).limit(PackageVersion::PER_PAGE).ids.filter_map do |id|
        next unless PackageVersion.where(id:, status: "uploaded").update_all(status: "checking", updated_at: Time.current) == 1

        @semaphore.async(parent: task) { intake(id) }
      end
    end

    private

    # The reason and remediation can name server paths: they go to the operator's console, never
    # to the log's fields or a finding.
    def probe_sandbox
      availability = @sandbox.availability
      @confinement = Confinement.new(supported: availability.supported?, backend: availability.runs_on.to_s)
      return @log.info("intake.sandbox_ready") if availability.supported?

      why = Colmena::Doctor.explain(availability)
      $stderr.write("Colmena intake sandbox unavailable: #{why} Uploads will be rejected until it works; run bin/colmena doctor.\n")
      @log.error("intake.sandbox_unavailable")
    rescue => error # a probe that crashes must not stop the runner; Intake::Cell still fails closed
      @confinement ||= Confinement.new(supported: false, backend: "") # keep what the probe found if logging raised
      @log.error("intake.sandbox_unavailable", error_class: error.class.name)
    end

    def intake(id)
      @pipeline.call(PackageVersion.find(id))
    rescue => error # the pipeline rejects on its own errors; this is the last line of defence
      @log.error("intake.crashed", package_version_id: id, error_class: error.class.name)
    end
  end
end
