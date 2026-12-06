# frozen_string_literal: true

require "logger"

module Colmena
  module Worker
    # The worker's state across host connections and what it does with each host message:
    # configure once, then execute, cancel, reflect and ping. Runs execute on their own threads
    # so cancel and ping still answer while they work.
    class Service
      attr_reader :outbox, :package

      def initialize(package:, reflecting: false, outbox: Outbox.new)
        @package = package
        @reflecting = reflecting
        @outbox = outbox
        @runs = {}
        @lock = Mutex.new
        @load_error = nil
      end

      def reflecting? = @reflecting

      # Reflect mode: the entry nexo.yml names, loaded with nothing bound.
      def load_manifest_entry
        @package.load(@package.manifest_entry)
      rescue Package::Error, StandardError, ScriptError => e
        @load_error = describe(e)
      end

      def ready = {type: "ready", ruby: RUBY_VERSION, nexo_ai: Nexo::VERSION}

      def handle(message)
        case message["type"]
        when "ping" then outbox.write(type: "pong")
        when "configure" then configure(message)
        when "execute" then execute(message)
        when "cancel" then cancel(message)
        when "reflect" then reflect
        when "resume" then error("resume is not supported yet")
        else error("unknown message type: #{message["type"].to_s[0, 40]}")
        end
      end

      def error(message) = outbox.write(type: "error", message:)

      private

      def configure(message)
        return error("configure is not used in reflect mode") if reflecting?
        return error("already configured") if Runtime.settings

        settings = Configuration.settings(message)
        Configuration.apply(settings)
        Runtime.settings = settings
        @package.load(settings.entry)
      rescue Package::Error, StandardError, ScriptError => e
        error(describe(e, settings))
      end

      def execute(message)
        run = Run.new(message["run_id"].to_s, outbox:)
        return error("execute needs a run_id") if run.id.empty?
        return run.result("failed", error: "not_configured") unless Runtime.settings && @package.loaded?

        target = @package.target or return run.result("failed", error: "target_ambiguous")
        payload = message["payload"] || {}
        return run.result("failed", error: "invalid_payload") unless payload.is_a?(Hash)
        return error("run #{run.id} is already running") unless claim(run)

        run.nexo_run = Nexo.config.run_store.create(workflow_class: target.name || AgentRun.name, payload:)
        Thread.new { perform(run, target, payload) }
      end

      def perform(run, target, payload)
        Thread.current.report_on_exception = false
        run.within do
          target.execute(run.nexo_run, payload: payload.transform_keys(&:to_sym))
          run.finish
        end
      rescue StandardError, ScriptError, SecurityError, SystemStackError, NoMemoryError => e
        run.fail(e)
      ensure
        @lock.synchronize { @runs.delete(run.id) } unless run.suspended?
      end

      def cancel(message)
        run = @lock.synchronize { @runs[message["run_id"].to_s] } or return error("unknown run #{message["run_id"].to_s[0, 40]}")
        held = run.suspended?
        run.cancel!
        begin
          Nexo::Workflow.cancel(run.nexo_run.id)
        rescue Nexo::Error, KeyError
          nil
        end
        return unless held

        @lock.synchronize { @runs.delete(run.id) }
        run.result("cancelled")
      end

      def reflect
        return error(@load_error) if @load_error
        return error("the package is not loaded") unless @package.loaded?

        outbox.write({type: "reflection", **@package.reflection})
      end

      def claim(run) = @lock.synchronize { @runs.key?(run.id) ? false : (@runs[run.id] = run) }

      # Class and a short message, with every bound credential taken out and PII redacted.
      def describe(error, settings = Runtime.settings)
        text = "#{error.class}: #{error.message}"
        Configuration.credentials(settings).each { |value| text = text.gsub(value, "[secret]") }
        Runtime.redactor.redact(text)[0, 300]
      end
    end
  end
end
