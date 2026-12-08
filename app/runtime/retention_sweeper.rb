# frozen_string_literal: true

require "async"
require_relative "../../lib/colmena/log"

module Runtime
  # Hourly: when Setting#run_retention_days is set, purges the content of runs finished before
  # that many days ago (events, messages, saved files, payload, result, error), BATCH runs per short
  # transaction. Run rows and usage records stay: they are the cost history. With the same setting,
  # agent memory entries not written within that many days are deleted (#purge_memories). Webhook
  # deliveries are pruned every hour too (Delivery.prune!), whatever the setting, and so are
  # claimed or expired password reset links (PasswordReset.prune!).
  class RetentionSweeper
    EVERY = 3600
    BATCH = 500

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "retention sweeper"

    def initialize(every: EVERY, log: Colmena::Log.new)
      @every = every
      @log = log
    end

    def run(_task)
      loop do
        sweep
        prune_deliveries
        prune_password_resets
      rescue => error
        @log.error("retention.failed", error_class: error.class.name)
      ensure
        sleep @every
      end
    end

    # Returns how many deliveries were deleted.
    def prune_deliveries(now: Time.current)
      pruned = Delivery.prune!(now:)
      @log.info("retention.deliveries_pruned", count: pruned) if pruned.positive?
      pruned
    end

    # Agent memory entries whose last write is before `cutoff` (#sweep's, so only while
    # run_retention_days is set). Returns how many were deleted.
    def purge_memories(cutoff)
      purged = AgentMemory.where(updated_at: ...cutoff).delete_all
      @log.info("retention.memories_purged", count: purged) if purged.positive?
      purged
    end

    # Returns how many password reset links were deleted.
    def prune_password_resets(now: Time.current)
      pruned = PasswordReset.prune!(now:)
      @log.info("retention.password_resets_pruned", count: pruned) if pruned.positive?
      pruned
    end

    # Returns how many runs were purged.
    def sweep(now: Time.current)
      days = Setting.current&.run_retention_days
      return 0 unless days

      cutoff = now - days.days
      purge_memories(cutoff)
      purged = 0
      loop do
        ids = Run.where(content_purged_at: nil, finished_at: ...cutoff).order(:id).limit(BATCH).pluck(:id)
        break if ids.empty?

        Run.transaction do
          RunEvent.where(run_id: ids).delete_all
          RunMessage.where(run_id: ids).delete_all
          RunOutput.where(run_id: ids).delete_all
          Run.where(id: ids).update_all(payload: nil, result: nil, error_message: nil, content_purged_at: now, updated_at: now)
        end
        purged += ids.size
      end
      @log.info("retention.purged", count: purged) if purged.positive?
      purged
    end
  end
end
