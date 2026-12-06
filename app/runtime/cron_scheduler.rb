# frozen_string_literal: true

require "async"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"

module Runtime
  # Fires schedule triggers. Each pass calls #tick and then sleeps until the soonest of EVERY
  # seconds or the earliest next_fire_at. Trigger#fire! claims each slot with a conditional
  # UPDATE, so a trigger fires once per slot. Errors are logged per pass (cron.failed) and the
  # loop goes on.
  class CronScheduler
    EVERY = 15
    BATCH = 50

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "cron scheduler"

    def initialize(every: EVERY, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @every = every
      @broadcaster = broadcaster
      @log = log
    end

    def run(_task)
      loop do
        tick
      rescue => error
        @log.error("cron.failed", error_class: error.class.name)
      ensure
        sleep pause
      end
    end

    # Fires every unpaused schedule due at `now`, oldest first, at most BATCH. Database work only
    # (no Sync/Async block), so it runs in a test outside a reactor. Returns how many it claimed.
    def tick(now = Time.current)
      Trigger.schedule.active.where(next_fire_at: ..now).order(:next_fire_at, :id).limit(BATCH).includes(:package).count do |trigger|
        trigger.fire!(now:, broadcaster: @broadcaster, log: @log)
      end
    end

    # Seconds until the next pass: EVERY, or less when a schedule is due sooner.
    def pause(now = Time.current)
      soonest = Trigger.schedule.active.minimum(:next_fire_at)
      soonest ? (soonest - now).clamp(1, @every) : @every
    end
  end
end
