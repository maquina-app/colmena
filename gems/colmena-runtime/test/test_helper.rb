# frozen_string_literal: true

require "minitest/autorun"
require "webmock/minitest"
require "json"
require "open3"
require "socket"
require "timeout"
require "tmpdir"
require "colmena/worker"

WebMock.disable_net_connect!
Colmena::Worker::Hooks.install

module ColmenaRuntimeTest
  ROOT = File.expand_path("..", __dir__)
  FIXTURE = File.expand_path("fixtures/support_package", __dir__)
  # An agent under Nexo's :approve gate: its write tool and MCP tools hold for a person.
  HELD_FIXTURE = File.expand_path("fixtures/held_package", __dir__)
  # An agent under :auto: its write tool runs without asking, unless the input is untrusted.
  TRUSTING_FIXTURE = File.expand_path("fixtures/trusting_package", __dir__)
  EXE = File.join(ROOT, "exe/colmena-worker")
  RESPONSES = "https://api.openai.com/v1/responses"
  CONFIGURE = {
    "type" => "configure",
    "providers" => [{"provider" => "openai", "api_key" => "sk-test-0000000000000000", "model" => "gpt-4.1-mini"}],
    "mcp" => {"crm" => {"transport" => "http", "url" => "https://crm.example.mx/mcp", "token" => "crm-token-123", "allow" => ["find_contact"]}},
    "secrets" => {}, "hosts" => ["api.example.mx"], "limits" => {}, "entry" => "agent.rb"
  }.freeze

  # Collects worker → host lines, parsed.
  class Lines
    def initialize = @queue = Thread::Queue.new

    def write(line) = @queue << JSON.parse(line)

    def all = [].tap { |lines| lines << @queue.pop until @queue.empty? }

    # Every line up to and including the first one the block accepts.
    def until(timeout: 10)
      seen = []
      loop do
        line = @queue.pop(timeout:) or raise "no matching line in #{timeout}s; saw #{seen.inspect}"
        seen << line
        return seen if yield(line)
      end
    end
  end

  # An MCP server's `find_contact`, offline: records what it was called with.
  class FindContact < RubyLLM::Tool
    description "Finds a CRM contact."
    parameter :email, type: :string

    class << self
      attr_accessor :received, :reply

      def tool_name = "find_contact"
    end

    def execute(email:)
      self.class.received = email
      RubyLLM::MCP::Result.new({"content" => [{"type" => "text", "text" => self.class.reply.to_s}]})
    end
  end

  FakeMcpClient = Struct.new(:settings) do
    def tools = [FindContact.new]

    def close = nil
  end

  # Nexo::MCP's client factory seam: builds the fake client in place of RubyLLM.mcp.
  module FakeMcp
    def self.mcp(**settings) = FakeMcpClient.new(settings)
  end

  # One configured worker for the whole process: configure is once per worker, and the fixture's
  # code loads once.
  def self.service
    @service ||= Colmena::Worker::Service.new(package: Colmena::Worker::Package.new(FIXTURE)).tap do |service|
      lines = Lines.new
      service.outbox.attach(lines)
      service.handle(CONFIGURE)
      errors = lines.all.select { it["type"] == "error" }
      raise "configure failed: #{errors.inspect}" if errors.any?
    end
  end

  # A second service on the same (configured) process, serving the held package. configure is
  # process-wide and once, so the shared service configures first and this one only loads.
  def self.held_service
    @held_service ||= begin
      service
      Colmena::Worker::Service.new(package: Colmena::Worker::Package.new(HELD_FIXTURE).load("agent.rb"))
    end
  end

  # A third service on the same process, serving the :auto package.
  def self.trusting_service
    @trusting_service ||= begin
      service
      Colmena::Worker::Service.new(package: Colmena::Worker::Package.new(TRUSTING_FIXTURE).load("agent.rb"))
    end
  end

  def worker_env = {"BUNDLE_GEMFILE" => File.join(ROOT, "Gemfile")}

  # Scripted Responses API replies; answers the request bodies the provider received.
  def stub_model(*outputs)
    bodies = []
    stub_request(:post, RESPONSES).to_return do |request|
      bodies << request.body
      output = (outputs.size > 1) ? outputs.shift : outputs.first
      {status: 200, headers: {"Content-Type" => "application/json"}, body: JSON.generate(
        id: "resp_#{bodies.size}", object: "response", status: "completed", model: "gpt-4.1-mini",
        output: [output], usage: {input_tokens: 20, output_tokens: 5, total_tokens: 25}
      )}
    end
    bodies
  end

  def function_call(name, arguments)
    {type: "function_call", id: "fc_#{name}", call_id: "call_#{name}", name:, arguments: JSON.generate(arguments), status: "completed"}
  end

  def reply(text)
    {type: "message", id: "msg_1", role: "assistant", status: "completed", content: [{type: "output_text", text:, annotations: []}]}
  end

  # Runs `payload` on the shared worker; answers every line up to its result.
  def execute(payload, run_id:, service: ColmenaRuntimeTest.service, **extra)
    send_message(service, {"type" => "execute", "run_id" => run_id, "payload" => payload, "trusted" => true, **extra}) do |line|
      line["type"] == "result" && line["run_id"] == run_id
    end
  end

  # Hands `message` to `service`; answers every line up to the first the block accepts.
  def send_message(service, message, &done)
    lines = Lines.new
    service.outbox.attach(lines)
    Nexo::MCP.stub_client_factory(FakeMcp) do
      service.handle(message)
      lines.until(&done)
    end
  ensure
    service.outbox.detach(lines)
  end

  # Executes on the held service until the run's held event; answers the lines.
  def execute_until_held(run_id, **extra)
    send_message(ColmenaRuntimeTest.held_service, {"type" => "execute", "run_id" => run_id, "payload" => {}, "trusted" => true, **extra}) do |line|
      (line["type"] == "event" && line["kind"] == "held") || line["type"] == "result"
    end
  end

  # Resumes a held run on the held service; answers the lines up to its result.
  def resume(run_id, input)
    send_message(ColmenaRuntimeTest.held_service, {"type" => "resume", "run_id" => run_id, "input" => input}) do |line|
      %w[result error].include?(line["type"])
    end
  end
end
