require "bundler/setup"
Bundler.require(:default, :test)
require "minitest/autorun"
require "ruby_llm/test"

RubyLLM::Models.singleton_class.prepend(RubyLLM::Test::ResolveWithTestProvider)

require_relative "../agent"
