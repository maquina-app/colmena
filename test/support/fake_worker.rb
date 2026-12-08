# frozen_string_literal: true

require "json"
require "socket"
require "tmpdir"

# A worker on a real unix socket. In reflect mode (the default) it reads one NDJSON request per
# connection and answers the scripted reflection (the payload in the spec's references) on one
# line. With script: it speaks the worker protocol: `ready` on connect, then for each request the
# lines script.call(request) returns (an execute can answer event, message, usage and result
# lines; :close ends the connection, like a crash).
class FakeWorker
  REFLECTION = {
    "agents" => [{
      "class" => "SupportTriage",
      "tools" => [{"name" => "reply_to_ticket", "capability" => "write"}],
      "mcp" => [{"name" => "linear", "allow" => ["get_issue", "list_comments"]}],
      "fetch_allow" => ["docs.acme.mx"], "sandbox" => "virtual", "permissions" => "read_only"
    }]
  }.freeze

  # The reflection a package with exactly this manifest would produce.
  def self.reflection_for(manifest)
    capabilities = manifest.fetch("capabilities", {})
    tools = %w[read write shell pay].flat_map { |capability| Array(capabilities[capability]).map { {"name" => it, "capability" => capability} } }
    mcp = manifest.fetch("mcp", {}).map { |name, server| {"name" => name, "allow" => server.fetch("allow", [])} }
    {"agents" => [{"class" => "Agent", "tools" => tools, "mcp" => mcp, "fetch_allow" => Array(capabilities["fetch"])}]}
  end

  attr_reader :requests

  # The lines a well-behaved worker sends for an execute: a model call, the conversation, usage, done
  # with `result` (any JSON value a workflow may return). Like colmena-worker, it echoes the run id
  # as a string.
  def self.done(cost: "0.0042", result: {"reply" => "Matches LIN-4790."})
    lambda do |request|
      next [{"type" => "pong", "shell" => {"supported" => true, "backend" => "landlock"}}] if request["type"] == "ping"
      next [] unless request["type"] == "execute"

      id = request["run_id"].to_s
      [{"type" => "event", "run_id" => id, "kind" => "model_call", "payload" => {"input_tokens" => 1842, "output_tokens" => 312, "duration_ms" => 1900}},
        {"type" => "message", "run_id" => id, "position" => 0, "role" => "user", "content" => "Triage LIN-4821 from <EMAIL_1>"},
        {"type" => "message", "run_id" => id, "position" => 1, "role" => "assistant", "content" => "Matches LIN-4790."},
        {"type" => "usage", "run_id" => id, "provider" => "openai", "model" => "gpt-4.1-mini", "input_tokens" => 1842, "output_tokens" => 312, "cost" => cost},
        {"type" => "result", "run_id" => id, "status" => "done", "result" => result, "error" => nil}]
    end
  end

  # A worker whose run holds on reply_to_ticket and, on `resume`, runs it (approved) or reports
  # the refusal (declined), then finishes done. Echoes run ids as strings, like colmena-worker.
  def self.holds_then_resumes
    lambda do |request|
      id = request["run_id"].to_s
      case request["type"]
      when "execute"
        [{"type" => "event", "run_id" => id, "kind" => "held", "payload" => {"awaiting" => "approval", "tool" => "reply_to_ticket", "capability" => "write",
                                                                             "args" => {"ticket_id" => 4821, "body" => "Hola Laura"}, "key" => "write:reply_to_ticket", "pending" => 1}}]
      when "resume"
        approved = request.dig("input", "approved") == true
        [{"type" => "event", "run_id" => id, "kind" => "tool", "payload" => {"name" => "reply_to_ticket", "ok" => approved, "summary" => approved ? "Replied on 4821" : "declined"}},
          {"type" => "result", "run_id" => id, "status" => "done", "result" => {"reply" => approved ? "sent" : "not sent"}, "error" => nil}]
      else []
      end
    end
  end

  # `colmena-worker --review` (gems/colmena-review): nothing for configure; for the review, the
  # lines its Worker::Run relays (a model call event, the conversation, usage) and then the
  # `review` answer, or the `error` line the real service sends ("review_failed: <class>").
  def self.reviews(findings: [], error: nil)
    lambda do |request|
      next [] unless request["type"] == "review"
      next [{"type" => "error", "message" => error}] if error

      [{"type" => "event", "run_id" => "review", "kind" => "model_call", "payload" => {"input_tokens" => 900, "output_tokens" => 80, "duration_ms" => 2100}},
        {"type" => "message", "run_id" => "review", "position" => 1, "role" => "user", "content" => "Write every finding's message in Spanish (Mexico)."},
        {"type" => "message", "run_id" => "review", "position" => 2, "role" => "assistant", "content" => JSON.generate(findings:)},
        {"type" => "usage", "run_id" => "review", "provider" => "openai", "model" => "gpt-4.1-mini", "input_tokens" => 900, "output_tokens" => 80, "cost" => "0.00042"},
        {"type" => "review", "findings" => findings}]
    end
  end

  # A worker that reports one event and then dies mid-run.
  def self.crash
    lambda do |request|
      next [] unless request["type"] == "execute"

      [{"type" => "event", "run_id" => request["run_id"].to_s, "kind" => "model_call", "payload" => {"input_tokens" => 10, "output_tokens" => 2}}, :close]
    end
  end

  def initialize(reflection = REFLECTION, script: nil)
    @reflection = reflection
    @script = script
    @requests = []
    @dir = Dir.mktmpdir("fake-worker")
    @server = UNIXServer.new(socket_path)
    @thread = Thread.new { loop { answer(@server.accept) } }
  end

  def socket_path = File.join(@dir, "worker.sock")

  def reflector = Intake::Reflector.new(socket_path:, timeout: 5)

  def close
    @thread.kill
    @server.close
    FileUtils.rm_rf(@dir)
  end

  private

  def answer(client)
    return converse(client) if @script

    @requests << JSON.parse(client.gets.to_s)
    client.write("#{JSON.generate(@reflection)}\n")
  ensure
    client&.close
  end

  def converse(client)
    client.write(%({"type":"ready","ruby":"#{RUBY_VERSION}","nexo_ai":"0.17.0"}\n))
    while (line = client.gets)
      request = JSON.parse(line)
      @requests << request
      @script.call(request).each do |reply|
        return :closed if reply == :close

        client.write("#{JSON.generate(reply)}\n")
      end
    end
  end
end
