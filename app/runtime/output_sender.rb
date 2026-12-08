# frozen_string_literal: true

require "async"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "../../lib/colmena/webhook"

module Runtime
  # Sends each done run's result and files to its trigger's "Send outputs to" URL. Wakes on
  # "deliveries" (Run#finish! queued one) or every EVERY seconds, and sends the due
  # OutputDelivery rows one at a time (OutputDelivery#attempt!: claimed, signed, retried after
  # 30 s and 5 min, at most 3 attempts). Errors are logged per row and the loop goes on. Never
  # logs a URL, header or body.
  class OutputSender
    EVERY = 5

    def self.default = @default ||= new

    def self.run(task) = default.run(task)

    def self.to_s = "output sender"

    def initialize(every: EVERY, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new,
      http: Colmena::Webhook.new(timeout: OutputDelivery::TIMEOUT, deadline: OutputDelivery::DEADLINE))
      @every = every
      @broadcaster = broadcaster
      @log = log
      @http = http
    end

    def run(_task)
      queue = @broadcaster.subscribe("deliveries")
      loop do
        pass
        queue.pop(timeout: @every)
      end
    ensure
      @broadcaster.unsubscribe("deliveries", queue) if queue
    end

    # Attempts every delivery due at `now`, oldest first. Returns how many were attempted. Each
    # attempt is signed and rescheduled at its own send time: the ones before it may have taken
    # minutes, and receivers refuse a timestamp more than 300 s off.
    def send_due(now: Time.current)
      OutputDelivery.due(now).pluck(:id).count do |id|
        OutputDelivery.find_by(id:)&.attempt!(http: @http, now: [now, Time.current].max, broadcaster: @broadcaster, log: @log)
      rescue => error
        @log.error("delivery.failed", output_delivery_id: id, error_class: error.class.name)
        false
      end
    end

    private

    # One send_due; a failed pass (the database busy) is logged and must not stop every later delivery.
    def pass
      send_due
    rescue => error
      @log.error("delivery.failed", error_class: error.class.name)
    end
  end
end
