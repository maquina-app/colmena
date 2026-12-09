# frozen_string_literal: true

require "test_helper"

# The image runs the Ruby the suite runs: a .ruby-version bump that misses the Dockerfile ships
# an older Ruby (and its unpatched CVEs) while CI stays green on the new one.
class ToolchainTest < ColmenaTest
  test "the Dockerfile builds on the Ruby in .ruby-version" do
    ruby_version = Colmena.root.join(".ruby-version").read.strip
    dockerfile = Colmena.root.join("Dockerfile").read

    assert_equal [ruby_version], dockerfile.scan(/^ARG RUBY_VERSION=(\S+)$/).flatten
    assert_includes dockerfile, "(#{ruby_version}, as .ruby-version)", "the Dockerfile's comment names the same Ruby"
  end
end
