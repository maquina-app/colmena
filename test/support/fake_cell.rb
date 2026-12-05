# frozen_string_literal: true

require "json"
require "rbconfig"
require "tmpdir"
require "yaml"

# The intake cell's process boundary: a real child process (Intake::Cell spawns it with the same
# scrubbed env, rlimits and pipe) that prints scripted JSON instead of running nexo-pack.
class FakeCell
  GOOD_MANIFEST = YAML.safe_load_file(Colmena.root.join("gems/nexo_pack/test/fixtures/good_package/nexo.yml")).freeze

  # good_package's nexo.yml with some keys replaced.
  def self.manifest(**changes) = GOOD_MANIFEST.merge(changes.transform_keys(&:to_s))

  def initialize(manifest:, findings: [], exit_status: 0, sleep_for: 0)
    @dir = Dir.mktmpdir("fake-cell")
    @output = File.join(@dir, "answer.json")
    File.write(@output, JSON.generate({"manifest" => manifest, "findings" => findings}))
    @exit_status = exit_status
    @sleep_for = sleep_for
  end

  def cell(timeout: Intake::Cell::TIMEOUT)
    script = "sleep #{@sleep_for}; $stdout.write(File.read(#{@output.inspect})); exit #{@exit_status}"
    Intake::Cell.new(command: [RbConfig.ruby, "-e", script], timeout:)
  end

  def close = FileUtils.rm_rf(@dir)
end
