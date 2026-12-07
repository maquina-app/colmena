require "bundler/setup"
Bundler.require(:default, :test)
require "minitest/autorun"
require "ruby_llm/test"

# Every model call goes to ruby_llm-test's stub provider: offline, no keys.
RubyLLM::Models.singleton_class.prepend(RubyLLM::Test::ResolveWithTestProvider)

require_relative "../agent"

# The stub resolves models through ruby_llm's registry, which wants a
# configured provider; the key is never sent anywhere.
RubyLLM.configure { |config| config.openai_api_key = "stubbed" }
NotesDeskAgent.model "gpt-4.1-mini"

module Minitest
  class Test
    def setup
      RubyLLM::Test.reset
    end
  end
end
