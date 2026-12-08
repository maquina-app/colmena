# frozen_string_literal: true

module NexoPack
  module Stages
    # S2: syntax, and the code's tools, hosts and memory calls against what nexo.yml declares.
    # The cross-checks need a loaded manifest.
    module Facts
      module_function

      def call(dir, files, manifest)
        facts = NexoPack::Facts.collect(dir, files)
        findings = facts["syntax_errors"].map do |error|
          finding("syntax", "high", error["path"], "Ruby syntax error: #{error["message"]}", line: error["line"])
        end
        return findings unless manifest.loaded?

        findings + tool_findings(facts, manifest) + host_findings(facts, manifest) + memory_findings(facts, manifest)
      end

      def memory_findings(facts, manifest)
        return [] if manifest.memory?

        facts["memory_calls"].map do |call|
          finding("undeclared_memory", "high", call["path"], "Colmena.memory is called but capabilities.memory is not true in nexo.yml", line: call["line"])
        end
      end

      def tool_findings(facts, manifest)
        undeclared = facts["tools"].flat_map do |declaration|
          capability = declaration["capability"]
          next [] unless NexoPack::Manifest::TOOL_CAPABILITIES.include?(capability)

          (declaration["names"] - manifest.capability(capability)).map do |tool|
            finding("undeclared_tool", "high", declaration["path"],
              "#{tool} is declared with capability: :#{capability} but is not under capabilities.#{capability} in nexo.yml",
              line: declaration["line"], tool:, capability:)
          end
        end
        defined = facts["tool_classes"].map { it["tool"] }
        unused = NexoPack::Manifest::TOOL_CAPABILITIES.flat_map do |capability|
          (manifest.capability(capability) - defined).map do |tool|
            finding("unused_capability", "medium", "nexo.yml",
              "capabilities.#{capability} lists #{tool}, but no Colmena::Tool class defines it", tool:, capability:)
          end
        end
        undeclared + unused
      end

      def host_findings(facts, manifest)
        allowed = manifest.capability("fetch")
        facts["http_hosts"].filter_map do |call|
          where = "#{call["path"]}:#{call["line"]}"
          if call["host"].nil?
            finding("dynamic_host", "medium", "nexo.yml", "ctx.http host in #{where} is not a literal", file: call["path"], file_line: call["line"])
          elsif !allowed.include?(call["host"])
            finding("undeclared_host", "high", call["path"], "ctx.http reaches #{call["host"]}, which is not under capabilities.fetch in nexo.yml",
              line: call["line"], host: call["host"])
          end
        end
      end

      def finding(category, severity, path, message, line: nil, **data)
        Finding.new(stage: "s2", category:, severity:, path:, line:, message:, data:)
      end
    end
  end
end
