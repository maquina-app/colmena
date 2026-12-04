# frozen_string_literal: true

module NexoPack
  # The single entry point Colmena's intake and `nexo-pack lint` share.
  module Lint
    module_function

    # Findings from S0–S3, sorted by path, line, stage, then category and
    # message so ties come out the same on every run. A stage that raises
    # becomes a blocking finding; it never hides the other stages.
    def run(dir, files: nil)
      dir = File.expand_path(dir)
      files ||= Tree.files(dir)
      manifest = nil
      findings = guard("s1") { (manifest = Manifest.load(dir)).findings.dup }
      manifest ||= Manifest.new(nil, [])
      findings.concat(guard("s0") { Stages::Tree.call(dir, files) })
      findings.concat(guard("s1") { Stages::Manifest.call(dir, manifest, files) }) if manifest.loaded?
      findings.concat(guard("s2") { Stages::Facts.call(dir, files, manifest) })
      findings.concat(guard("s3") { Stages::Cops.call(dir, files) })
      findings.sort_by { |finding| [finding.path, finding.line || 0, finding.stage, finding.category, finding.message] }
    end

    def guard(stage)
      yield
    rescue => error
      [Finding.new(stage:, category: "internal_error", severity: "high", path: ".",
        message: "The #{stage.upcase} check failed: #{error.class}: #{error.message}", data: {error: error.class.name})]
    end
  end
end
