# frozen_string_literal: true

require "prism"

module NexoPack
  module Stages
    # S1 beyond the schema: the Ruby range, Gemfile, .ruby-version and
    # Gemfile.lock agree with each other and with the platform, and the files
    # nexo.yml names exist.
    module Manifest
      FLOOR, CEILING = Limits::RUBY.requirements.map(&:last).minmax

      module_function

      def call(dir, manifest, files)
        findings = []
        text = manifest.runtime("ruby")
        range = requirement(text)
        findings << range_finding(text) if text && !(range && bounded?(range))
        findings.concat(ruby_file_findings(dir, range, text)) if range
        findings.concat(lockfile_findings(dir, range, requirement(manifest.runtime("nexo_ai"))))
        findings << missing("entry", manifest.entry, files) if manifest.entry
        findings << missing("inputs", manifest.inputs_schema, files) if manifest.inputs_schema
        findings.compact
      end

      def requirement(text)
        Gem::Requirement.new(*text.split(",").map(&:strip)) if text
      rescue Gem::Requirement::BadRequirementError
        nil
      end

      # True when the range has a floor >= 4.0 and a ceiling inside `< 4.2`.
      def bounded?(range)
        floors = []
        capped = false
        range.requirements.each do |op, version|
          floors << version if %w[>= > = ~>].include?(op)
          capped ||= case op
          when "<" then version <= CEILING
          when "<=", "=" then version < CEILING
          when "~>" then version.bump <= CEILING
          else false
          end
        end
        floors.any? && floors.max >= FLOOR && capped
      end

      def range_finding(text)
        high("ruby_range", "nexo.yml", "runtime.ruby #{text.inspect} must stay inside #{Limits::RUBY}", range: text, platform: Limits::RUBY.to_s)
      end

      def ruby_file_findings(dir, range, text)
        findings = []
        gemfile_ruby = gemfile_ruby(dir)
        unless gemfile_ruby && requirement(gemfile_ruby.join(","))&.requirements&.sort == range.requirements.sort
          found = gemfile_ruby ? gemfile_ruby.map(&:inspect).join(", ") : "none"
          findings << Finding.new(stage: "s1", category: "ruby_range", severity: "medium", path: "Gemfile",
            message: "The Gemfile's ruby line (#{found}) must equal runtime.ruby #{text.inspect}", data: {gemfile: found, range: text})
        end
        version = read(dir, ".ruby-version")&.strip&.delete_prefix("ruby-")
        unless version && Gem::Version.correct?(version) && range.satisfied_by?(Gem::Version.new(version))
          findings << high("ruby_version", ".ruby-version", ".ruby-version (#{version || "missing"}) must satisfy runtime.ruby #{text.inspect}", version: version.to_s, range: text)
        end
        findings
      end

      # The string arguments of the Gemfile's top-level `ruby` call, read with Prism.
      def gemfile_ruby(dir)
        source = read(dir, "Gemfile") or return
        call = Prism.parse(source).value.statements.body.find do |node|
          node.is_a?(Prism::CallNode) && node.name == :ruby && node.receiver.nil?
        end
        call&.arguments&.arguments&.grep(Prism::StringNode)&.map(&:unescaped)
      end

      def lockfile_findings(dir, range, nexo_ai)
        lock = read(dir, "Gemfile.lock")
        return [high("lockfile", "Gemfile.lock", "Gemfile.lock is missing; run bundle lock")] unless lock

        findings = []
        locked_ruby = lock[/^RUBY VERSION\n\s+ruby (\d+(?:\.\d+)*)/, 1]
        if locked_ruby.nil?
          findings << high("lockfile", "Gemfile.lock", "Gemfile.lock has no RUBY VERSION; add the ruby line to the Gemfile and run bundle lock")
        elsif range && !range.satisfied_by?(Gem::Version.new(locked_ruby))
          findings << high("lockfile", "Gemfile.lock", "Gemfile.lock's RUBY VERSION #{locked_ruby} is outside runtime.ruby", locked: locked_ruby, range: range.to_s)
        end
        locked_nexo = lock[/^    nexo_ai \(([^)\s]+)\)$/, 1]
        if locked_nexo.nil?
          findings << high("nexo_ai", "Gemfile.lock", "Gemfile.lock does not lock nexo_ai")
        elsif nexo_ai && !nexo_ai.satisfied_by?(Gem::Version.new(locked_nexo))
          findings << high("nexo_ai", "Gemfile.lock", "Gemfile.lock locks nexo_ai #{locked_nexo}, outside runtime.nexo_ai #{nexo_ai}", locked: locked_nexo, range: nexo_ai.to_s)
        end
        findings
      end

      def missing(category, path, files)
        return if files.include?(path)

        high(category, "nexo.yml", "#{path} is named in nexo.yml but is not in the package", file: path)
      end

      def read(dir, name)
        path = File.join(dir, name)
        File.read(path) if File.file?(path) && !File.symlink?(path)
      end

      def high(category, path, message, **data)
        Finding.new(stage: "s1", category:, severity: "high", path:, message:, data:)
      end
    end
  end
end
