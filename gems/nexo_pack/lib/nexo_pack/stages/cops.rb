# frozen_string_literal: true

require "herb"
require "rubocop"

Dir[File.expand_path("../cops/nexo/*.rb", __dir__)].each { |cop| require cop }

module NexoPack
  module Stages
    # S3: the Nexo/ cops over every .rb file and the Ruby inside every .erb
    # file, parsed by Prism. One RuboCop team is built per run and reused for
    # every file. Severities are NexoPack's, not RuboCop's.
    module Cops
      SEVERITIES = {
        "Nexo/NoEval" => "critical",
        "Nexo/NoShell" => "high",
        "Nexo/NoRawNetwork" => "high",
        "Nexo/NoFileEscape" => "high",
        "Nexo/NoDynamicRequire" => "high",
        "Nexo/NoGlobalMutation" => "medium",
        "Nexo/ToolCapabilityDeclared" => "high"
      }.freeze
      TARGET_RUBY = 4.0

      module_function

      def call(dir, files)
        team = RuboCop::Cop::Team.mobilize(registry, config, raise_error: true)
        NexoPack::Facts.ruby_sources(dir, files).flat_map do |path, source|
          processed = RuboCop::ProcessedSource.new(source, TARGET_RUBY, path, parser_engine: :parser_prism)
          next [] unless processed.valid_syntax? # S2 reports syntax errors

          team.investigate(processed).offenses.map { |offense| finding(path, offense) }
        end
      end

      def finding(path, offense)
        Finding.new(stage: "s3", category: offense.cop_name, severity: SEVERITIES.fetch(offense.cop_name),
          path:, line: offense.line, message: offense.message)
      end

      def registry
        RuboCop::Cop::Registry.new(SEVERITIES.keys.map { |name| RuboCop::Cop::Nexo.const_get(name.delete_prefix("Nexo/")) })
      end

      def config
        @config ||= RuboCop::Config.new(
          {"AllCops" => {"ParserEngine" => "parser_prism", "TargetRubyVersion" => TARGET_RUBY}}
            .merge(SEVERITIES.keys.to_h { |name| [name, {"Enabled" => true}] }),
          File.join(NexoPack::ROOT, ".nexo-cops.yml")
        )
      end
    end
  end
end
