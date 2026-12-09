# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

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
        # What the host already has, by signature (how many times): see #restored.
        @sent = Hash.new(0)
        @tool_names = {}
        @lock = Mutex.new
        @cancelled = false
      end

      # False when the execute said `"trusted" => false` (a webhook's payload): every agent built
      # during the run gets an :approve gate (Hooks::Agent) and no standing approvals.
      attr_writer :trusted

      def trusted? = @trusted != false

      # The standing approvals the execute seeded into the Nexo run ({"mcp:<tool>:*" => true}).
      attr_writer :seeded_approvals

      def seeded_approvals = @seeded_approvals || {}

      # The run read something an untrusted run wrote (Colmena::Memory#get): from now on it is
      # untrusted. Every agent's gate is live (Hooks::LiveGate), so the next write, shell, fetch,
      # pay or MCP call holds for a person, even inside a prompt already running; the seeded
      # standing approvals are taken back, while decisions a person made during this run stay;
      # provider-side tools are cleared before the next request (#attach). Anything that taints a
      # run goes through here.
      def taint!
        @trusted = false
        seeded = seeded_approvals
        state = nexo_run&.state
        approvals = state.is_a?(Hash) ? state["__approvals__"] : nil
        return unless seeded.any? && approvals.is_a?(Hash)

        nexo_run.state = state.merge("__approvals__" => approvals.reject { |key, _| seeded.key?(key) })
        nexo_run.save_state! if nexo_run.respond_to?(:save_state!)
      end

      def cancel! = (@cancelled = true)

      # The run's own directory under the worker's TMPDIR: where its local sandbox is rooted and
      # the only place its shell commands may write. Made on first use, removed with the result.
      def workspace = @lock.synchronize { @workspace ||= Dir.mktmpdir("run") }

      # This run's own Nexo::Sandboxes::Local, for a Local the package built outside any run
      # (Hooks::LocalSandbox forwards to it, while this run is Run.current): rooted at #workspace.
      def local_sandbox = @local_sandbox ||= Nexo::Sandboxes::Local.new

      # A shell command found no sandbox to run in: the host logs it (ids only).
      def shell_unavailable = @outbox.write({type: "shell_unavailable", run_id: id})

      def cancelled? = @cancelled

      # Wires a chat built during this run: redaction and cancellation before every provider
      # request (ruby_llm's before_request), messages and model calls as they land, tool calls
      # around their execution. An untrusted run's requests carry no provider-side tools (a web
      # search the gate can't see): see Untrusted.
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
        chat.singleton_class.prepend(DeclineNote.for(run), Restored.for(run), Untrusted.for(run))
      end

      # Clears provider-side tools before every request of an untrusted run (ruby_llm 2.2.3's
      # with_provider_tools(nil), chat.rb:838). It hooks provider_completion (chat.rb:2422), not
      # before_request: the request already carries @provider_tools when before_request runs, so
      # clearing there would only reach the next request.
      module Untrusted
        def self.for(run)
          Module.new do
            define_method(:provider_completion) do |**options, &block|
              with_provider_tools(nil) unless run.trusted?
              super(**options, &block)
            end
            private :provider_completion
          end
        end
      end

      # A resume rebuilds the chat from its saved transcript (Nexo sets `chat.messages = …`), so
      # every earlier message comes back as a new object. Without this they would be relayed a
      # second time and the host would store the conversation twice.
      module Restored
        def self.for(run)
          Module.new do
            define_method(:messages=) do |saved|
              super(saved)
              run.restored(self)
            end
          end
        end
      end

      # Marks the messages of a chat just restored from a transcript as relayed, one for each
      # copy the host was already sent; a message it never got is still relayed.
      def restored(chat)
        @lock.synchronize do
          left = @sent.dup
          chat.messages.each do |message|
            signature = signature_of(message)
            next unless left[signature].positive?

            left[signature] -= 1
            @relayed[message] = true
          end
        end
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
            @sent[signature_of(message)] += 1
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

      # An MCP server the run couldn't sign in to or start (McpUnavailable, also as a cause) is
      # named by its message. Any other error is its class and its message ("Pkg::Failed: /x
      # answered HTTP 401"), without bound credentials, redacted like a tool's summary and cut to one line of SUMMARY
      # characters, so the run page can say what went wrong; the bare class when it has none.
      def fail(error)
        return result("cancelled") if cancelled?

        unavailable = error
        unavailable = unavailable.cause until unavailable.nil? || unavailable.is_a?(McpUnavailable)
        result("failed", error: unavailable ? redactor.redact(unavailable.message[0, SUMMARY]) : described(error))
      end

      def result(status, result: nil, error: nil)
        send_line("result", status:, result: redactor.redact_deep(result), error:)
      ensure
        remove_workspace
      end

      def remove_workspace
        @local_sandbox = nil
        dir = @lock.synchronize { @workspace.tap { @workspace = nil } }
        FileUtils.rm_rf(dir) if dir
      end

      def suspended? = nexo_run&.status == "suspended"

      # "0.0000096" from 9.6e-06; nil when the provider has no price.
      def self.cost(amount)
        return if amount.nil?

        text = format("%.10f", amount).sub(/0+\z/, "")
        text.end_with?(".") ? "#{text}0" : text
      end

      private

      # Every bound credential comes out first (the redactor knows only patterns and personal data),
      # then format characters (bidi overrides, zero-width) go with the line breaks.
      def described(error)
        name = error.class.name
        message = Configuration.credentials(Runtime.settings).reduce(error.message.to_s) { |text, value| text.gsub(value, "[secret]") }
        message = redactor.redact(message).gsub(/[\s\p{Cc}\p{Cf}]+/, " ").strip[0, SUMMARY]
        (message.empty? || message == name) ? name : "#{name}: #{message}"
      end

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

      # What makes a restored message the one the host already has: its role, the call it
      # answers and the text that was relayed.
      def signature_of(message) = [message.role.to_s, message.tool_call_id.to_s, content_of(message)]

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
