# frozen_string_literal: true

require "async"
require "async/semaphore"
require "json"
require "socket"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "token_broker"
require_relative "memory_broker"
require_relative "output_broker"

module Runtime
  # The host's end of one worker's unix socket: NDJSON framing (lines capped like
  # Intake::Reflector), a write timeout, the version's concurrency (an Async::Semaphore sized by
  # limits.concurrency) and the routing of what the worker says to Run methods. Never holds a
  # transaction across a socket call: each message is read, then handled.
  #
  # Each execute waits on its own inbox for the worker's result. limits.timeout bounds it; at
  # the end the run is cancelled with cancel_reason "timeout" and a limit event. A cancel (user,
  # timeout or max_cost) gives the worker GRACE seconds to answer; after that the host finishes
  # the run as cancelled and ignores what the worker says about it later.
  #
  # A `token` request (an OAuth MCP server's access token) is answered on the same socket with
  # the same request_id, from a child task: the read loop never waits on the authorization
  # server (Runtime::TokenBroker).
  #
  # A `memory` request (Colmena.memory) is answered inline, in the read loop, so a put is always
  # staged before the `result` line that follows it (Runtime::MemoryBroker). A run's staged
  # writes live in @staged until its result: applied in Run#finish! when it is done, discarded on
  # every other ending (failed, cancelled, given up, interrupted, the connection closed). A
  # suspended run keeps them across hold and resume.
  #
  # An `output` request (Colmena.output) is answered inline too, so a saved file is committed
  # before the run's `result` (Runtime::OutputBroker). A run's upload in progress is dropped at its
  # result, when the host gives it up and when the connection closes.
  class WorkerConnection
    MAX_LINE = 1024**2
    WRITE_TIMEOUT = 10
    GRACE = 30
    # Event kinds a worker may report; the rest are the host's own.
    WORKER_EVENTS = %w[model_call tool held].freeze
    MAX_EVENT_BYTES = 8 * 1024
    # A held event carries the call's real arguments for the Inbox. Over this, the arguments are
    # dropped (args_omitted) but the run still suspends: a hold is never lost.
    MAX_HELD_BYTES = 64 * 1024
    HOLDS = %w[approval input].freeze
    # Events, messages and usage lines one run may send in all (each is capped in size on its own).
    # Past it the run fails and the worker is told to stop: package code can't fill the database.
    MAX_LINES = 10_000

    class Closed < StandardError; end

    attr_reader :version_id, :backend

    # The worker's shell sandbox from its latest pong ({supported:, backend:}), nil before one.
    attr_reader :shell

    def initialize(socket, version_id:, concurrency: 1, backend: nil, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new,
      write_timeout: WRITE_TIMEOUT, grace: GRACE, token_broker: TokenBroker.default, memory: false, outputs: false, max_lines: MAX_LINES)
      @socket = socket
      @memory_broker = MemoryBroker.new(version_id:, declared: memory, broadcaster:, log:)
      @output_broker = OutputBroker.new(version_id:, declared: outputs, broadcaster:, log:)
      @staged = {}
      @token_broker = token_broker
      @version_id = version_id
      @backend = backend
      @broadcaster = broadcaster
      @log = log
      @write_timeout = write_timeout
      @grace = grace
      @semaphore = Async::Semaphore.new(concurrency)
      @claimed = Set.new
      @inboxes = {}
      @sent = Set.new
      @cancelled = Set.new
      # Held runs: out of their slot, still open in the worker until a decision (#resume) or a cancel.
      @suspended = Set.new
      # Lines counted per run (MAX_LINES), seeded from the database the first time a run speaks here.
      @lines = {}
      @max_lines = max_lines
      @last_pong = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # One line from the worker, parsed (nil at end of stream). Raises Closed on an oversized line.
    def read
      line = @socket.gets("\n", MAX_LINE)
      return if line.nil?
      raise Closed, "line over #{MAX_LINE} bytes" unless line.end_with?("\n")

      message = JSON.parse(line)
      message.is_a?(Hash) ? message : {}
    rescue JSON::ParserError
      {}
    end

    # Writes one message as a line, within the write timeout.
    def write(message)
      line = "#{JSON.generate(message)}\n"
      Async::Task.current.with_timeout(@write_timeout) { @socket.write(line) }
    end

    # Closes the socket and wakes every waiting execute: a dead worker answers nothing more.
    def close
      @socket.close
      @staged.clear
      @output_broker.clear
      @inboxes.each_value { it.push(:closed) }
    end

    # Whether another run of this version may be claimed now.
    def free? = @claimed.size < @semaphore.limit

    def reserve(run_id) = @claimed << run_id

    # Seconds since the last pong.
    def silence = Process.clock_gettime(Process::CLOCK_MONOTONIC) - @last_pong

    # Runs one claimed run on the worker, in its own task: waits its turn, sends execute, then
    # waits for the result, the timeout or a cancel. A run cancelled before its turn is finished
    # here, never sent.
    # `approvals` are the package's standing approvals ({"mcp:<tool>:*" => true}); `pii` the
    # personal data values to seed the run's redactor with ([[value, kind]]).
    def execute(run_id, payload:, timeout:, trusted: true, approvals: {}, pii: [])
      converse(run_id, self.class.execute_message(run_id, payload:, trusted:, approvals:, pii:), timeout)
    end

    # The execute line: `trusted` false makes the worker hold every write, shell, fetch, pay and
    # MCP call for a person; approvals and pii are sent only when there are any.
    def self.execute_message(run_id, payload:, trusted: true, approvals: {}, pii: [])
      message = {"type" => "execute", "run_id" => run_id, "payload" => payload, "trusted" => trusted}
      message["approvals"] = approvals if approvals.present?
      message["pii"] = pii if pii.present?
      message
    end

    # A person decided a held run (Decision): the worker resumes it from its saved conversation.
    # Like #execute: it takes a slot again, with a fresh timeout and the same cancel handling. A
    # run this connection doesn't hold (the worker restarted meanwhile) is interrupted.
    def resume(run_id, input:, timeout:)
      unless @suspended.delete?(run_id)
        @staged.delete(run_id)
        Run.find_by(id: run_id, package_version_id: @version_id)&.finish!("interrupted", broadcaster: @broadcaster)
        return
      end

      @claimed << run_id
      converse(run_id, {"type" => "resume", "run_id" => run_id, "input" => input}, timeout)
    end

    # Asks the worker to stop run_id at its next step (once), which starts the grace period; a
    # run whose execute isn't sent yet is told right after it (or never sent: #execute). A
    # suspended run has no execute waiting: it is told at once, and the worker answers with its
    # cancelled result right away (colmena-runtime's Service#cancel); a dead worker interrupts it.
    def cancel(run_id)
      return write({"type" => "cancel", "run_id" => run_id}) if @suspended.delete?(run_id)
      return unless @claimed.include?(run_id) && @cancelled.add?(run_id)

      send_cancel(run_id) if @sent.include?(run_id)
    end

    # Routes one worker message to its run. Synchronous (no socket, no reactor needed), except a
    # token request, answered from a child task of the read loop's, and memory and output
    # requests, answered inline on the socket.
    def handle(message)
      case message["type"]
      when "pong" then pong(message)
      # The worker already took bound credentials out (Service#describe); Log scrubs it again.
      when "error" then @log.error("worker.error", package_version_id: @version_id, error_message: message["message"].to_s[0, 300])
      when "shell_unavailable" then @log.error("shell.unavailable", package_version_id: @version_id, run_id: run_id_of(message))
      when "event", "message", "usage", "result" then route(message)
      when "token" then Async::Task.current.async { answer_token(message) }
      when "memory" then answer_memory(message)
      when "output" then answer_output(message)
      end
    end

    # Writes the answer to a worker's token request: {"type" => "token", "request_id", and
    # "access_token" or "error"}. A request without a valid request_id gets no answer.
    def answer_token(message)
      reply = token_reply(message)
      write(reply) if reply
    rescue IOError, SystemCallError, Async::TimeoutError # the worker went away
      nil
    end

    def token_reply(message) = @token_broker.answer(message, version_id: @version_id)

    # Writes the answer to a worker's memory request; a request without a valid request_id gets none.
    def answer_memory(message)
      reply = memory_reply(message)
      write(reply) if reply
    rescue IOError, SystemCallError, Async::TimeoutError # the worker went away
      nil
    end

    def memory_reply(message) = @memory_broker.answer(message, run_id: run_id_of(message), claimed: @claimed, staged: @staged)

    # Writes the answer to a worker's output request; a request without a valid request_id gets none.
    def answer_output(message)
      reply = output_reply(message)
      write(reply) if reply
    rescue IOError, SystemCallError, Async::TimeoutError # the worker went away
      nil
    end

    def output_reply(message) = @output_broker.answer(message, run_id: run_id_of(message), claimed: @claimed)

    private

    # Only a boolean and a short backend name are kept: the worker reports, the host never trusts more.
    def pong(message)
      @last_pong = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      shell = message["shell"]
      return unless shell.is_a?(Hash) && [true, false].include?(shell["supported"])

      @shell = {supported: shell["supported"], backend: shell["backend"].to_s[/\A[a-z_]{1,20}\z/].to_s}
    end

    # Waits its turn, sends `message`, then waits for the result, the timeout or a cancel. A run
    # cancelled before its turn is finished here, never sent.
    def converse(run_id, message, timeout)
      inbox = @inboxes[run_id] = Thread::Queue.new
      @semaphore.acquire do
        next give_up(run_id) if @cancelled.include?(run_id)

        write(message)
        @sent << run_id
        send_cancel(run_id) if @cancelled.include?(run_id)
        await(run_id, inbox, timeout)
      end
    rescue IOError, SystemCallError, Async::TimeoutError # the worker went away: its supervisor interrupts the run
      nil
    ensure
      [@inboxes, @claimed, @sent, @cancelled, @lines].each { it.delete(run_id) }
    end

    def send_cancel(run_id)
      write({"type" => "cancel", "run_id" => run_id})
      @inboxes[run_id]&.push(:cancel)
    end

    def await(run_id, inbox, timeout)
      deadline = clock + timeout
      cancelling = false
      loop do
        case inbox.pop(timeout: [deadline - clock, 0].max)
        when :result, :closed, :held then return
        when :cancel
          deadline = clock + @grace unless cancelling
          cancelling = true
        when nil
          return give_up(run_id) if cancelling

          limit!(run_id, "timeout", "seconds" => timeout)
          deadline = clock + @grace
          cancelling = true
        end
      end
    end

    # The worker didn't answer a cancel in time (or never got the run): the host finishes it, and
    # #route drops whatever the worker says about it later (it is no longer in a worker).
    def give_up(run_id)
      writes = @staged.delete(run_id)
      @output_broker.drop(run_id)
      Run.find_by(id: run_id)&.finish!("cancelled", memory_writes: writes, broadcaster: @broadcaster)
      @log.info("run.finished", run_id:, status: "cancelled")
    end

    # A limit was reached: cancel with its reason and a limit event naming the cap.
    def limit!(run_id, reason, cap)
      run = Run.find_by(id: run_id)
      return unless run&.cancel!(by: nil, reason:, broadcaster: @broadcaster)

      run.record_event!("limit", {"reason" => reason, **cap}, broadcaster: @broadcaster)
      cancel(run_id)
    end

    def route(message)
      run_id = run_id_of(message)
      return unless run_id

      # A result ends the run's staging and upload whatever happens to it below.
      if message["type"] == "result"
        writes = @staged.delete(run_id)
        @output_broker.drop(run_id)
      end

      run = Run.find_by(id: run_id, package_version_id: @version_id, status: Run::IN_WORKER)
      return unless run
      return too_many_lines(run) if message["type"] != "result" && over_lines?(run)

      case message["type"]
      when "event" then event(run, message)
      when "message" then run.record_message!(position: message["position"], role: message["role"].to_s, content: message["content"]&.to_s,
        tool_name: message["tool_name"]&.to_s&.slice(0, 100))
      when "usage" then usage(run, message)
      when "result" then result(run, message, writes)
      end
    end

    def over_lines?(run)
      @lines[run.id] ||= run.events.count + run.messages.count + run.usage_records.count
      (@lines[run.id] += 1) > @max_lines
    end

    # The run passed the line cap: it fails (its staged memory and upload dropped), its execute ends,
    # and the worker is told to stop; whatever it says about the run later is dropped (#route).
    def too_many_lines(run)
      @staged.delete(run.id)
      @output_broker.drop(run.id)
      @suspended.delete(run.id)
      error = "too_many_lines: the run sent more than #{@max_lines} events, messages and usage lines"
      return unless run.finish!("failed", error:, broadcaster: @broadcaster)

      @log.error("run.too_many_lines", run_id: run.id, package_version_id: @version_id, count: @max_lines)
      @inboxes[run.id]&.push(:result)
      Sync { write({"type" => "cancel", "run_id" => run.id}) }
    rescue IOError, SystemCallError, Async::TimeoutError # the worker went away
      nil
    end

    # The run a worker line is about: colmena-worker echoes the id as a string ("42"), so a
    # string of digits counts as well as an integer; anything else is no run.
    def run_id_of(message)
      id = message["run_id"]
      return id if id.is_a?(Integer)

      id.to_i if id.is_a?(String) && id.match?(/\A\d{1,18}\z/)
    end

    def event(run, message)
      kind = message["kind"].to_s
      payload = message["payload"].is_a?(Hash) ? message["payload"] : {}
      return unless WORKER_EVENTS.include?(kind)
      return hold(run, payload) if kind == "held"
      return unless JSON.generate(payload).bytesize <= MAX_EVENT_BYTES

      run.record_event!(kind, payload, broadcaster: @broadcaster)
    end

    # A held call or question, always recorded and always suspending.
    def hold(run, payload)
      run.record_event!("held", held_payload(payload), broadcaster: @broadcaster)
      suspend(run)
    end

    # Only the fields the Inbox reads, strings capped. An unknown `awaiting` is an approval
    # without arguments; arguments past MAX_HELD_BYTES are dropped (args_omitted).
    def held_payload(payload)
      known = HOLDS.include?(payload["awaiting"])
      held = {"awaiting" => known ? payload["awaiting"] : "approval", "tool" => payload["tool"].to_s[0, 200],
              "capability" => payload["capability"].to_s[0, 40].presence, "key" => payload["key"].to_s[0, 500].presence,
              "pending" => (payload["pending"] if payload["pending"].is_a?(Integer)), "message" => payload["message"]&.to_s&.slice(0, 2000),
              "args" => (payload["args"] if known), "truncated" => (true if payload["truncated"] == true)}.compact
      return held if JSON.generate(held).bytesize <= MAX_HELD_BYTES

      held.merge("args" => nil, "args_omitted" => true)
    end

    # A held call: the run waits for a person, so its execute ends (freeing the slot and stopping
    # the timeout) while the worker keeps it open.
    def suspend(run)
      return unless run.suspend!(broadcaster: @broadcaster)

      @suspended << run.id
      @inboxes[run.id]&.push(:held)
    end

    def usage(run, message)
      run.record_usage!(message, broadcaster: @broadcaster)
      limit!(run.id, "max_cost", "usd" => run.package_version.limits["max_cost_usd"]) if run.over_cost_cap?
    end

    def result(run, message, writes)
      status = Run::WORKER_RESULTS.include?(message["status"]) ? message["status"] : "failed"
      error = worker_error(message["error"])
      # Any JSON value a workflow returned: an object, an array, a string (a rendered report), a
      # number or a boolean. The line was parsed from JSON, so nothing else can arrive here.
      result = message["result"]
      @suspended.delete(run.id)
      finished = run.finish!(status, result:, error:, memory_writes: writes, broadcaster: @broadcaster)
      @log.info("run.finished", run_id: run.id, status: run.status) if finished
      log_memory(run, writes) if finished && run.done? && writes && !writes.empty?
      @inboxes[run.id]&.push(:result)
    end

    # The worker's own error shapes, the only text a run page and home show as a failure's reason:
    # an exception or workflow class name, the class with its one-line message as the worker's
    # redactor left it ("Pkg::Failed: /x answered HTTP 401", up to Worker::Run::SUMMARY characters),
    # a code ("target_ambiguous", "not_configured: Class"), or an MCP server's sign-in or start
    # failure. Package code shares the worker's socket, so any other text (several lines, or not
    # led by a class) is stored as "failed". Views escape it like any run text.
    # Worker::Run::SUMMARY, copied: the app's bundle doesn't load the worker.
    ERROR_MESSAGE = 200
    WORKER_ERRORS = [
      /\A[A-Z]\w*(::\w+)*\z/,
      /\A[A-Z]\w*(::\w+)*: [^\p{Cc}\p{Cf}]{1,#{ERROR_MESSAGE}}\z/,
      /\A[a-z]+(_[a-z]+)*(: [A-Z]\w*(::[A-Z]\w*)*)?\z/,
      /\Amcp [a-z0-9][a-z0-9_-]{0,62}: (sign-in expired|sign-in unavailable|not bound|couldn't start)\z/,
      /\Amcp server: not bound\z/
    ].freeze
    # A class name and its message.
    MAX_ERROR = 2 * ERROR_MESSAGE

    def worker_error(error)
      return unless error.is_a?(String) && !error.empty?

      (WORKER_ERRORS.any? { error.match?(it) }) ? error[0, MAX_ERROR] : "failed"
    end

    def log_memory(run, writes)
      if run.memory_dropped
        @log.error("memory.dropped", run_id: run.id, package_id: run.package_id, reason: run.memory_dropped)
      else
        @log.info("memory.committed", run_id: run.id, package_id: run.package_id, count: writes.size, bytes: writes.bytes)
      end
    end

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
