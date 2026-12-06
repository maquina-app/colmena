# frozen_string_literal: true

require "json"
require "rbconfig"
require "yaml"

# The intake cell's process boundary: a real child process that Intake::Cell runs through the real
# Intake::Sandbox with the same scrubbed env, and that prints scripted JSON instead of running
# nexo-pack. The answer is inlined into the script: the sandbox can't read a file outside its home.
class FakeCell
  GOOD_MANIFEST = YAML.safe_load_file(Colmena.root.join("gems/nexo_pack/test/fixtures/good_package/nexo.yml")).freeze

  # good_package's nexo.yml with some keys replaced.
  def self.manifest(**changes) = GOOD_MANIFEST.merge(changes.transform_keys(&:to_s))

  def initialize(manifest:, findings: [], exit_status: 0, sleep_for: 0)
    @answer = JSON.generate({"manifest" => manifest, "findings" => findings})
    @exit_status = exit_status
    @sleep_for = sleep_for
  end

  def cell(timeout: Intake::Cell::TIMEOUT)
    script = "sleep #{@sleep_for}; $stdout.write(#{@answer.inspect}); exit #{@exit_status}"
    Intake::Cell.new(command: [RbConfig.ruby, "-e", script], timeout:)
  end
end
