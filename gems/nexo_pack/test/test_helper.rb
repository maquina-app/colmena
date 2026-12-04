# frozen_string_literal: true

require "minitest/autorun"
require "webmock/minitest"
require "tmpdir"
require "fileutils"
require "stringio"
require "nexo_pack"

WebMock.disable_net_connect!

module NexoPackTest
  FIXTURES = File.expand_path("fixtures", __dir__)

  # A throwaway copy of a fixture package; the block gets its path.
  def with_fixture(name)
    Dir.mktmpdir("nexo-pack") do |tmp|
      dir = File.join(tmp, name)
      FileUtils.cp_r(File.join(FIXTURES, name), dir)
      yield dir
    end
  end

  def fixture(name) = File.join(FIXTURES, name)

  def categories(findings) = findings.map { [it.stage, it.category] }

  # Runs the CLI; returns [exit, stdout, stderr].
  def nexo_pack(*argv, cwd: Dir.pwd, env: {}, runner: CLI_RUNNER_UNUSED)
    out = StringIO.new
    err = StringIO.new
    status = NexoPack::CLI.new(out:, err:, env:, cwd:, runner:).call(argv)
    [status, out.string, err.string]
  end

  CLI_RUNNER_UNUSED = ->(*) { raise "the test runner was not expected to run" }
end
