# frozen_string_literal: true

require "async"
require "logger"
require_relative "../../lib/colmena/health"
require_relative "../../lib/colmena/log"
require_relative "intake_runner"
require_relative "supervisors"
require_relative "dispatcher"
require_relative "retention_sweeper"
require_relative "announcer"
require_relative "output_sender"
require_relative "cron_scheduler"
require_relative "backup_scheduler"

# Long-lived background tasks (dispatcher, cron scheduler, worker supervisors) that
# share the server's reactor. Each entry responds to `run(task)`.
module Runtime
  TASKS = [IntakeRunner, Supervisors, Dispatcher, RetentionSweeper, Announcer, CronScheduler, BackupScheduler, OutputSender].freeze

  READY_POLL = 5

  # Starts the tasks (#start) once the database is ready (Colmena::Health), then yields. On a
  # database still missing its tables every task would fail on each pass, and Supervisors would
  # give up for good, so until then it says why on stderr, once, and checks every `poll` seconds.
  # Answers the waiting task; the tasks themselves are children of `parent`.
  def self.start_when_ready(parent: Async::Task.current, ready: -> { Colmena::Health.ok? }, poll: READY_POLL, **)
    parent.async do
      unless ready.call
        $stderr.write("Colmena database not ready: run bin/colmena prepare. Background tasks start once it is.\n")
        sleep poll until ready.call
      end
      start(parent:, **)
      yield if block_given?
    end
  end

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
