# frozen_string_literal: true

module Colmena
  module Review
    # `colmena-worker --review`: configure once (the provider key arrives here, never through ENV),
    # then one `review` request, run on its own thread so ping still answers. Model calls are
    # relayed as `usage` lines through a Worker::Run (which also redacts every request); the
    # answer is one `review` line with the findings, or an `error` line naming only the error's
    # class. Prompts, sources and model output never leave as anything but that answer.
    class Service
      attr_reader :outbox

      def initialize(outbox: Worker::Outbox.new)
        @outbox = outbox
        @configured = false
      end

      def reflecting? = false

      def ready = {type: "ready", ruby: RUBY_VERSION, nexo_ai: Nexo::VERSION, review: true}

      def error(message) = outbox.write(type: "error", message:)

      def handle(message)
        case message["type"]
        when "ping" then outbox.write(type: "pong")
        when "configure" then configure(message)
        when "review" then Thread.new { review(message) }
        else error("unknown message type: #{message["type"].to_s[0, 40]}")
        end
      end

      # Synchronous, for the thread above and for tests.
      def review(message)
        Thread.current.report_on_exception = false
        return error("not_configured") unless @configured

        request = message["request"]
        return error("invalid_request") unless request.is_a?(Hash)

        run = Worker::Run.new("review", outbox:)
        result = run.within { Workflow.run(request.transform_keys(&:to_sym)) }
        outbox.write(type: "review", findings: result.result.to_h["findings"] || [])
      rescue Output::Invalid
        error("invalid_output")
      rescue StandardError, ScriptError => e
        error("review_failed: #{e.class.name[0, 80]}")
      end

      private

      def configure(message)
        return error("already configured") if @configured

        settings = Worker::Configuration.settings(message.merge("entry" => ""))
        Worker::Configuration.apply(settings)
        @configured = true
      rescue ArgumentError => e
        error("configure failed: #{e.class.name}")
      end
    end
  end
end
