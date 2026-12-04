# frozen_string_literal: true

module NexoPack
  # One lint result. `category` is stable (Colmena localizes by it and `data`),
  # `message` is English for the CLI.
  Finding = Data.define(:stage, :category, :severity, :path, :line, :message, :data) do
    def initialize(stage:, category:, severity:, path:, message:, line: nil, data: {})
      stage = stage.to_s
      severity = severity.to_s
      raise ArgumentError, "unknown stage #{stage}" unless Finding::STAGES.include?(stage)
      raise ArgumentError, "unknown severity #{severity}" unless Finding::SEVERITIES.include?(severity)

      super(stage:, category: category.to_s, severity:, path: path.to_s, line:, message:, data:)
    end

    def blocking? = Finding::BLOCKING.include?(severity)

    # True when this finding is at `level` or more severe.
    def at_least?(level) = Finding::SEVERITIES.index(severity) <= Finding::SEVERITIES.index(level.to_s)

    def location = line ? "#{path}:#{line}" : path

    # `Nexo/<Cop>` for S3, `S<n>/<category>` otherwise.
    def label = (stage == "s3") ? category : "#{stage.upcase}/#{category}"

    def to_h
      {"stage" => stage, "category" => category, "severity" => severity, "path" => path,
       "line" => line, "message" => message, "data" => data.transform_keys(&:to_s)}
    end
  end

  Finding::STAGES = %w[s0 s1 s2 s3].freeze
  Finding::SEVERITIES = %w[critical high medium low info].freeze
  Finding::BLOCKING = %w[critical high].freeze
end
