# frozen_string_literal: true

require "async"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"

module Runtime
  # Tells the team a run needs a person. Each {held:} on "notifications" (Run#suspend!) is
  # announced while the run still waits; every EVERY seconds, holds older than the setting's
  # reminder_minutes get one reminder each, claimed with a conditional UPDATE on reminded_at so a
  # hold is reminded once. A {trigger_failing:} (Run#finish!, a trigger's third failure in a row)
  # an {mcp_expired:} (McpConnection#expire!, an OAuth sign-in the server refused to refresh)
  # and a {delivery_failing:} (OutputDelivery, a trigger's third failed delivery in a row) are
  # announced once; a {run_failed:} (Run#finish!) too, when Avisos asks for failures, unless its
  # trigger's failing streak is already announced. Errors are logged per iteration and the loops
  # go on.
  class Announcer
    EVERY = 60

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "announcer"

    def initialize(every: EVERY, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new,
      notifier: ->(run, reminder:) { NotificationSetting.current.announce(run, reminder:) },
      trigger_notifier: ->(trigger) { NotificationSetting.current.announce_trigger(trigger) },
      mcp_notifier: ->(connection) { NotificationSetting.current.announce_mcp_expired(connection) },
      delivery_notifier: ->(trigger) { NotificationSetting.current.announce_delivery_failing(trigger) },
      failure_notifier: ->(run) { NotificationSetting.current.announce_run_failed(run) },
      failures_on: -> { NotificationSetting.current.notify_failures? })
      @every = every
      @trigger_notifier = trigger_notifier
      @mcp_notifier = mcp_notifier
      @delivery_notifier = delivery_notifier
      @failure_notifier = failure_notifier
      @failures_on = failures_on
      @broadcaster = broadcaster
      @log = log
      @notifier = notifier
    end

    def run(task)
      queue = @broadcaster.subscribe("notifications")
      reminders = task.async { remind_every }
      while (message = queue.pop)
        announce(message)
      end
    ensure
      reminders&.cancel
      @broadcaster.unsubscribe("notifications", queue) if queue
    end

    # Announces a new hold, if the run still waits. True when announced.
    def held(run_id)
      run = Run.suspended.find_by(id: run_id) or return false
      @notifier.call(run, reminder: false)
      true
    end

    # Announces a trigger that just failed FAILING_AT times in a row. True when announced.
    def trigger_failing(trigger_id)
      trigger = Trigger.find_by(id: trigger_id) or return false
      @trigger_notifier.call(trigger)
      true
    end

    # Announces a trigger whose last DELIVERY_FAILING_AT output deliveries failed. True when announced.
    def delivery_failing(trigger_id)
      trigger = Trigger.find_by(id: trigger_id) or return false
      @delivery_notifier.call(trigger)
      true
    end

    # Announces a run that failed or was interrupted, when Avisos asks for failures: the first of
    # its agent's failing streak only (Run#first_failure?), so an agent that keeps failing says so
    # once until a run of it finishes done. A run whose trigger reached Trigger::FAILING_AT
    # failures in a row is left to that announcement. True when announced.
    def run_failed(run_id)
      return false unless @failures_on.call

      run = Run.where(status: %w[failed interrupted]).includes(:package, :trigger).find_by(id: run_id) or return false
      return false if run.trigger && run.trigger.consecutive_failures >= Trigger::FAILING_AT
      return false unless run.first_failure?

      @failure_notifier.call(run)
      true
    end

    # Announces an MCP server whose OAuth sign-in expired, while it still is. True when announced.
    def mcp_expired(connection_id)
      connection = McpConnection.where.not(expired_at: nil).find_by(id: connection_id) or return false
      @mcp_notifier.call(connection)
      true
    end

    # Claims and announces the reminders due at `now`. Returns how many.
    def remind(now: Time.current)
      minutes = NotificationSetting.current.reminder_minutes or return 0
      due = Run.suspended.where(reminded_at: nil).where(held_at: ..(now - minutes * 60)).pluck(:id)
      due.count do |id|
        next false unless Run.suspended.where(id:, reminded_at: nil).update_all(reminded_at: now) == 1

        @notifier.call(Run.find(id), reminder: true)
        true
      end
    end

    private

    def announce(message)
      return unless message.is_a?(Hash)

      held(message[:held]) if message[:held]
      trigger_failing(message[:trigger_failing]) if message[:trigger_failing]
      mcp_expired(message[:mcp_expired]) if message[:mcp_expired]
      delivery_failing(message[:delivery_failing]) if message[:delivery_failing]
      run_failed(message[:run_failed]) if message[:run_failed]
    rescue => error
      @log.error("notify.failed", error_class: error.class.name)
    end

    def remind_every
      loop do
        remind
      rescue => error
        @log.error("notify.failed", error_class: error.class.name)
      ensure
        sleep @every
      end
    end
  end
end
