# frozen_string_literal: true

require "json"

module Colmena
  module Worker
    # One execute: its redactor, and the relay of what its chats do to the host as `event`,
    # `message` and `usage` lines, every one redacted. Lives on the run's fiber (inherited by the
    # threads it starts) so chats and tools built during the run find it.
    class Run
      SUMMARY = 200
      MAX_CONTENT = 100_000
      # A held call's string arguments are cut to this many bytes (plus "…") before relaying.
      MAX_ARG_BYTES = 16 * 1024
      MAX_QUESTION = 2_000

      attr_reader :id, :redactor
      attr_accessor :nexo_run
      # The reason given with the last decline (`resume {approved: false, note:}`), nil without one.
      attr_accessor :decline_note

      def self.current = Fiber[:colmena_run]

      def initialize(id, outbox:)
        @id = id
        @outbox = outbox
        @redactor = Redactor.new
        @position = 0
        @relayed = {}.compare_by_identity
        @tool_names = {}
        @lock = Mutex.new
        @cancelled = false
      end

      def cancel! = (@cancelled = true)

      def cancelled? = @cancelled

      # Wires a chat built during this run: redaction and cancellation before every provider
      # request (ruby_llm's before_request), messages and model calls as they land, tool calls
      # around their execution.
      def attach(chat)
        run = self
        started = nil
        chat.before_request do |payload|
          raise RubyLLM::CancelledError if run.cancelled?

          run.relay_messages(chat)
          run.redactor.redact_request!(payload)
          started = clock
        end
        chat.after_message do |message|
          run.relay_messages(chat)
          run.model_call(message, started) if message.role == :assistant && started
        end
        chat.around_tool_call do |tool_call, &proceed|
          run.within { run.tool(tool_call, proceed.call) }
        end
        chat.singleton_class.prepend(DeclineNote.for(run))
      end

      # The person's decline reason, as the model sees it. Nexo declines a gated call through the
      # tool's approval resolver, so ruby_llm answers the refusal itself from #decline_note (which
      # only Chat#decline fills); a question declined through Nexo's own loop reaches #decline.
      # Both fall back to the run's note, so the model gets {"action" => "decline", "note" => …}.
      module DeclineNote
        def self.for(run)
          Module.new do
            define_method(:decline) do |question, note = nil|
              super(question, note.to_s.strip.empty? ? run.decline_note : note)
            end

            define_method(:decline_note) do |tool_call|
              super(tool_call) || (RubyLLM::Question.declined(run.decline_note) if run.decline_note)
            end
            private :decline_note
          end
        end
      end

      # Runs the block with this run current on the calling fiber (tool threads).
      def within
        previous = Fiber[:colmena_run]
        Fiber[:colmena_run] = self
        yield
      ensure
        Fiber[:colmena_run] = previous
      end

      def relay_messages(chat)
        fresh = @lock.synchronize do
          chat.messages.reject { @relayed.key?(it) }.map do |message|
            @relayed[message] = true
            Array(message.tool_calls&.values).each { |call| @tool_names[call.id] = call.name }
            [message, @position += 1]
          end
        end
        fresh.each do |message, position|
          send_line("message", position:, role: message.role.to_s, content: content_of(message),
            tool_name: (@tool_names[message.tool_call_id] if message.role == :tool))
        end
      end

      def model_call(message, started)
        tokens = message.tokens
        input = tokens&.input.to_i
        output = tokens&.output.to_i
        event("model_call", input_tokens: input, output_tokens: output, duration_ms: ((clock - started) * 1000).round)
        send_line("usage", provider: message.provider&.to_s, model: message.model_id, input_tokens: input,
          output_tokens: output, cost: self.class.cost(message.cost&.total))
      end

      def tool(tool_call, result)
        ok, text = outcome(result)
        event("tool", name: tool_call.name.to_s, ok:, summary: redactor.redact(text)[0, SUMMARY])
        result
      end

      def event(kind, payload) = send_line("event", kind:, payload: redactor.redact_deep(payload))

      # The Nexo run ended: `result` for done, failed and cancelled; a held call (`:approve`) or a
      # question is reported as a `held` event and the run stays open for `resume`.
      def finish
        case nexo_run.status
        when "done" then result("done", result: nexo_run.result)
        when "cancelled" then result("cancelled")
        when "suspended" then held
        else result("failed", error: "Nexo::Workflow::#{nexo_run.status}")
        end
      end

      def fail(error) = cancelled? ? result("cancelled") : result("failed", error: error.class.name)

      def result(status, result: nil, error: nil)
        send_line("result", status:, result: redactor.redact_deep(result), error:)
      end

      def suspended? = nexo_run&.status == "suspended"

      # "0.0000096" from 9.6e-06; nil when the provider has no price.
      def self.cost(amount)
        return if amount.nil?

        text = format("%.10f", amount).sub(/0+\z/, "")
        text.end_with?(".") ? "#{text}0" : text
      end

      private

      # What the person decides on. Unlike other events it carries real values (restored), for the
      # Inbox only: the host stores it encrypted and shows it to those who can decide.
      def held
        state = nexo_run.state || {}
        payload = state["__input__"].is_a?(Array) ? question_hold(state["__input__"]) : approval_hold(state)
        send_line("event", kind: "held", payload:)
      end

      def question_hold(questions)
        question = questions.first || {}
        {awaiting: "input", tool: question["tool"].to_s, key: question["key"].to_s,
         message: redactor.restore(question["message"].to_s)[0, MAX_QUESTION]}
      end

      def approval_hold(state)
        pending = state["__approval__"] || {}
        tool, detail = pending["tool"].to_s.split(" ", 2)
        waiting = Array(state["__approvals_pending__"])
        args, truncated = cut(redactor.restore((pending["capability"].to_s == "mcp") ? pending["args"] : parse(detail)))
        {awaiting: "approval", tool: tool.to_s, capability: pending["capability"].to_s, args:,
         key: waiting.first&.dig("key"), pending: waiting.size, truncated: (true if truncated)}.compact
      end

      # A gated package tool's detail is "name {json}": the arguments, or nil when unreadable.
      def parse(detail)
        value = JSON.parse(detail.to_s)
        value.is_a?(Hash) ? value : nil
      rescue JSON::ParserError
        nil
      end

      # [value with every string over MAX_ARG_BYTES cut, whether any was].
      def cut(value)
        cut = false
        walk = lambda do |item|
          case item
          when String
            next item if item.bytesize <= MAX_ARG_BYTES

            cut = true
            "#{item.byteslice(0, MAX_ARG_BYTES).scrub("")}…"
          when Hash then item.transform_values(&walk)
          when Array then item.map(&walk)
          else item
          end
        end
        [walk.call(value), cut]
      end

      def send_line(type, **fields) = @outbox.write({type:, run_id: id, **fields})

      def content_of(message)
        content = message.content
        text = (content.is_a?(Hash) || content.is_a?(Array)) ? JSON.generate(content) : content.to_s
        if text.empty? && message.tool_calls&.any?
          text = message.tool_calls.values.map { "#{it.name} #{JSON.generate(it.arguments)}" }.join("\n")
        end
        redactor.redact(text)[0, MAX_CONTENT]
      end

      def outcome(result)
        if result.respond_to?(:text) && result.respond_to?(:error?)
          [!result.error?, result.text.to_s]
        elsif result.is_a?(Hash) && (error = result[:error] || result["error"])
          [false, error.to_s]
        else
          content = result.respond_to?(:content) ? result.content : result
          [true, content.is_a?(String) ? content : JSON.generate(content)]
        end
      rescue JSON::GeneratorError
        [true, result.to_s]
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
