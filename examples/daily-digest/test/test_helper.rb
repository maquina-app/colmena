require "bundler/setup"
Bundler.require(:default, :test)
require "minitest/autorun"
require "ruby_llm/test"

# Every model call goes to ruby_llm-test's stub provider: offline, no keys.
RubyLLM::Models.singleton_class.prepend(RubyLLM::Test::ResolveWithTestProvider)

# Colmena::Tool, Colmena.memory, its tools (Recall, Remember) and Colmena.output come from
# colmena-runtime, which Colmena's worker loads before the package and which isn't on rubygems;
# outside a run they raise. Tests use these Hash-backed stand-ins, which save at once (in
# Colmena, only a run that finishes done saves, and remember waits for a person first).
unless defined?(Colmena::Memory)
  module Colmena
    # ctx.http answers from FakeHttp: set Colmena::Tool.http to one with canned responses.
    class Tool < RubyLLM::Tool
      Context = Data.define(:http_double) do
        def http(host) = http_double.at(host)
      end

      class << self
        attr_accessor :http
      end

      def ctx = Context.new(http_double: Tool.http)
    end

    class Memory
      def initialize = @values = {}

      def get(key) = @values[key]

      def put(key, value) = @values[key] = value

      def delete(key) = @values.delete(key) && nil

      def keys = @values.keys.sort
    end

    # The memory tools under their short names, as the model sees them in Colmena.
    class MemoryTool < RubyLLM::Tool
      def self.tool_name = self::NAME
    end

    class Recall < MemoryTool
      NAME = "recall"
      description "Reads the value saved in this agent's memory under a key."
      parameter :key, type: :string, description: "The key to read"

      def execute(key:)
        value = Colmena.memory.get(key)
        value.nil? ? {"key" => key, "found" => false} : {"key" => key, "value" => value}
      end
    end

    class Remember < MemoryTool
      NAME = "remember"
      description "Saves a text value in this agent's memory under a key."
      parameter :key, type: :string, description: "The key to save under"
      parameter :value, type: :string, description: "The text to save"

      def execute(key:, value:) = Colmena.memory.put(key, value) && {"key" => key, "saved" => true}
    end

    def self.memory = @memory ||= Memory.new

    # {name => [type, content]} of the files this run saved.
    def self.outputs = @outputs ||= {}

    def self.output(name, content, type:) = (outputs[name] = [type, content]) && nil

    def self.forget! = @memory = @outputs = nil
  end
end

# A stand-in for ctx.http: answers each path from `responses` and records every request.
class FakeHttp
  Response = Data.define(:status, :body, :error) do
    def ok? = error.nil? && status.between?(200, 299)
    def json = JSON.parse(body)
  end

  attr_reader :requests

  def initialize(responses) = (@responses = responses) && (@requests = [])

  def at(host) = (@host = host) && self

  def get(path, params: nil, headers: {})
    @requests << [@host, path, params]
    answer = @responses.fetch(path)
    answer.is_a?(String) ? Response.new(status: nil, body: nil, error: answer) : Response.new(status: 200, body: JSON.generate(answer), error: nil)
  end
end

require_relative "../agent"

# The stub resolves models through ruby_llm's registry, which wants a
# configured provider; the key is never sent anywhere.
RubyLLM.configure { |config| config.openai_api_key = "stubbed" }
DailyDigestAgent.model "gpt-4.1-mini"

module Minitest
  class Test
    def setup
      RubyLLM::Test.reset
      Colmena.forget!
      Colmena::Tool.http = nil
    end
  end
end
