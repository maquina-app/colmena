# frozen_string_literal: true

require "async"
require "logger"
require_relative "../../lib/colmena/log"
require_relative "intake_runner"
require_relative "supervisors"
require_relative "dispatcher"
require_relative "retention_sweeper"
require_relative "announcer"
require_relative "cron_scheduler"
require_relative "backup_scheduler"

# Long-lived background tasks (dispatcher, cron scheduler, worker supervisors) that
# share the server's reactor. Each entry responds to `run(task)`.
module Runtime
  TASKS = [IntakeRunner, Supervisors, Dispatcher, RetentionSweeper, Announcer, CronScheduler, BackupScheduler].freeze

  # Starts each entry as a child of `parent`. A failing entry is logged and does not
  # stop the others; when the parent stops (SIGTERM), each child logs that it stopped.
  def self.start(parent: Async::Task.current, tasks: TASKS, logger: Logger.new($stdout))
    tasks.map do |entry|
      parent.async do |task|
        entry.run(task)
      rescue Async::Stop
        logger.info("runtime: stopped #{entry}")
        raise
      rescue => error
        logger.error("runtime: #{entry} failed: #{Colmena::Log.scrub(error.message)}")
      end
    end
  end
end
