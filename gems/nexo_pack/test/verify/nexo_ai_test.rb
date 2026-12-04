# frozen_string_literal: true

require "test_helper"

# API pin for the templates: nexo_ai 0.17's Workflow/Agent macros and
# ruby_llm-test 0.3's stubs, read from the installed gems' source (never
# loaded). Skipped where those gems aren't installed, e.g. on GitHub Actions.
class NexoAiVerifyTest < Minitest::Test
  def test_workflow_and_tools_api
    source = gem_source("nexo_ai", "0.17.0", "lib/nexo/agent.rb") + gem_source("nexo_ai", "0.17.0", "lib/nexo/workflow.rb")

    assert_includes source, "def tools(*list, capability: nil, defer: nil, detail: nil)"
    assert_includes source, "def agent(klass = nil)"
    assert_includes source, "def run_agent(prompt, max_turns: 25, mcp_owner: nil)"
    assert_includes source, "def instructions(value = nil)"
  end

  def test_ruby_llm_test_stubs
    source = gem_source("ruby_llm-test", "0.3.0", "lib/ruby_llm/test.rb") +
      gem_source("ruby_llm-test", "0.3.0", "lib/ruby_llm/test/resolve_with_test_provider.rb")

    assert_includes source, "def stub_response(body)"
    assert_includes source, "def reset"
    assert_includes source, "module ResolveWithTestProvider"
  end

  private

  def gem_source(name, version, file)
    root = Gem.path.map { File.join(it, "gems", "#{name}-#{version}") }.find { File.directory?(it) }
    skip "#{name} #{version} is not installed" unless root
    File.read(File.join(root, file))
  end
end
