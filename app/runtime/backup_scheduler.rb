# frozen_string_literal: true

require "async"
require "fugit"
require_relative "../../lib/colmena/backup"
require_relative "../../lib/colmena/log"

module Runtime
  # Nightly Colmena::Backup at 03:00 in the owner's time zone (UTC without an owner). fugit runs
  # the cron in the zone written at the end of its string (test/verify/fugit_dst_test.rb), and the
  # zone is read again before each wait, so a changed zone applies from the next night. A failed
  # backup is logged (backup.failed, error class only) and the loop goes on.
  class BackupScheduler
    CRON = "0 3 * * *"

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "backup scheduler"

    def initialize(backup: -> { Colmena::Backup.new.call }, log: Colmena::Log.new)
      @backup = backup
      @log = log
    end

    def run(_task)
      loop do
        sleep [next_fire - Time.now, 1].max
        back_up
      end
    end

    # One backup, logged. Returns the archive, or nil when it failed.
    def back_up
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      archive = @backup.call
      @log.info("backup.finished", bytes: archive.bytes, duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
      archive
    rescue => error
      @log.error("backup.failed", error_class: error.class.name)
      nil
    end

    # The next 03:00 in `zone` after `now`, as UTC.
    # A zone fugit can't read falls back to UTC rather than ending the nightly loop.
    def next_fire(now = Time.now, zone: owner_zone)
      Fugit::Cron.parse("#{CRON} #{zone}").next_time(now).to_t.utc
    rescue ArgumentError, NoMethodError
      Fugit::Cron.parse("#{CRON} UTC").next_time(now).to_t.utc
    end

    def owner_zone
      User.where(role: "owner").order(:id).pick(:time_zone) || "UTC"
    rescue ActiveRecord::ActiveRecordError
      "UTC"
    end
  end
end
