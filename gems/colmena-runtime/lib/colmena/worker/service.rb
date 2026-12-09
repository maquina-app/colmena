# frozen_string_literal: true

require "logger"

module Colmena
  module Worker
    # The worker's state across host connections and what it does with each host message:
    # configure once, then execute, cancel, reflect and ping, and the host's answers to the
    # worker's `token`, `memory` and `output` requests (Colmena::Host). Runs execute on their own threads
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
        @configure_error = nil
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
        when "ping" then outbox.write(type: "pong", shell: ShellRunner.probe.to_h)
        when "configure" then configure(message)
        when "execute" then execute(message)
        when "cancel" then cancel(message)
        when "reflect" then reflect
        when "resume" then resume(message)
        when "token", "memory", "output" then Host.deliver(message)
        else error("unknown message type: #{message["type"].to_s[0, 40]}")
        end
      end

      def error(message) = outbox.write(type: "error", message:)

      # The inputs a resume may carry, keys symbolized; nil for anything else.
      def self.resume_input(input)
        return unless input.is_a?(Hash)

        input = input.transform_keys(&:to_sym)
        case input.keys.sort
        when [:approved] then input if [true, false].include?(input[:approved])
        when [:approved, :remember] then input if input[:approved] == true && input[:remember] == true
        when [:approved, :note] then input if input[:approved] == false && input[:note].is_a?(String) && input[:note].size <= 500
        when [:answers] then input if answers?(input[:answers])
        end
      end

      def self.answers?(answers)
        answers.is_a?(Hash) && !answers.empty? && answers.all? { |key, value| key.is_a?(String) && value.is_a?(String) && value.size <= 4000 }
      end

      private

      def configure(message)
        return error("configure is not used in reflect mode") if reflecting?
        return error("already configured") if Runtime.settings

        @configure_error = nil
        @configure_error_class = nil
        settings = Configuration.settings(message)
        Configuration.apply(settings)
        Runtime.settings = settings
        Host.outbox = outbox
        @package.load(settings.entry)
      rescue Package::Error, StandardError, ScriptError => e
        @configure_error = describe(e, settings)
        @configure_error_class = e.class.name
        error(@configure_error)
      end

      # Why a run can't start: "not_configured", with the configure error's class when there was
      # one. The message goes only to the host's log (the `error` line): a run page shows no text
      # that could quote part of a bound credential.
      def not_configured = ["not_configured", @configure_error_class].compact.join(": ")

      def execute(message)
        run = Run.new(message["run_id"].to_s, outbox:)
        return error("execute needs a run_id") if run.id.empty?
        return run.result("failed", error: not_configured) unless Runtime.settings && @package.loaded?

        target = @package.target or return run.result("failed", error: "target_ambiguous")
        payload = message["payload"] || {}
        return run.result("failed", error: "invalid_payload") unless payload.is_a?(Hash)
        return error("run #{run.id} is already running") unless claim(run)

        run.trusted = message["trusted"] != false
        seed_personal_data(run.redactor, message["pii"])
        run.nexo_run = Nexo.config.run_store.create(workflow_class: target.name || AgentRun.name, payload:)
        run.seeded_approvals = seed_approvals(run.nexo_run, message["approvals"]) if run.trusted?
        Thread.new { perform(run) { target.execute(run.nexo_run, payload: payload.transform_keys(&:to_sym)) } }
      end

      # `resume {run_id, input}` for a held run: the person's decision, then the run carries on
      # from its saved conversation on a thread of its own, as an execute does.
      def resume(message)
        id = message["run_id"].to_s
        run = @lock.synchronize { @runs[id] }
        return error("unknown run #{id[0, 40]}") unless run&.suspended?

        input = self.class.resume_input(message["input"])
        return refuse_resume(run) unless input

        run.decline_note = input[:note]
        Thread.new do
          perform(run) do
            resumed = Nexo::Workflow.resume(run.nexo_run.id, input.except(:note))
            run.nexo_run = resumed if resumed.respond_to?(:status)
          end
        end
      end

      # `pii: [[value, kind], …]`: the values at the input fields the package declares as personal
      # data (the host reads them from the payload). Each reaches the model only as a placeholder.
      def seed_personal_data(redactor, pairs)
        return unless pairs.is_a?(Array)

        pairs.each { |pair| redactor.seed(*pair) if pair.is_a?(Array) && pair.size == 2 }
      end

      # Standing approvals (`approvals: {"mcp:<tool>:*" => true}`) the run starts with, so an MCP
      # tool approved always never holds. Any other key is dropped. An untrusted run gets none.
      # Answers what was seeded, so a taint can take it back (Run#taint!).
      def seed_approvals(nexo_run, approvals)
        return {} unless approvals.is_a?(Hash)

        seeded = approvals.select { |key, value| key.is_a?(String) && key.match?(/\Amcp:[^:\s]+:\*\z/) && value == true }
        return {} if seeded.empty?

        nexo_run.state = (nexo_run.state || {}).merge("__approvals__" => seeded)
        nexo_run.save_state! if nexo_run.respond_to?(:save_state!)
        seeded
      end

      def refuse_resume(run)
        @lock.synchronize { @runs.delete(run.id) }
        begin
          Nexo::Workflow.cancel(run.nexo_run.id)
        rescue Nexo::Error, KeyError
          nil
        end
        run.result("failed", error: "invalid_resume")
      end

      def perform(run)
        Thread.current.report_on_exception = false
        run.within do
          yield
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
