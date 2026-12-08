require "bundler/setup"
Bundler.require(:default, :test)
require "minitest/autorun"
require "ruby_llm/test"

# Every model call goes to ruby_llm-test's stub provider: offline, no keys.
RubyLLM::Models.singleton_class.prepend(RubyLLM::Test::ResolveWithTestProvider)

# Colmena.memory comes from colmena-runtime, which Colmena's worker loads before the package
# and which isn't on rubygems; outside a run it raises. Tests use this Hash-backed stand-in,
# which saves at once (in Colmena, only a run that finishes done saves).
unless defined?(Colmena::Memory)
  module Colmena
    class Memory
      def initialize = @values = {}

      def get(key) = @values[key]

      def put(key, value) = @values[key] = value

      def delete(key) = @values.delete(key) && nil

      def keys = @values.keys.sort
    end

    def self.memory = @memory ||= Memory.new

    def self.forget! = @memory = nil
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
    end
  end
end
