# frozen_string_literal: true

module NexoPack
  module Stages
    # S2: syntax, and the code's tools, hosts, memory and output calls against what nexo.yml declares.
    # The cross-checks need a loaded manifest.
    module Facts
      module_function

      def call(dir, files, manifest)
        facts = NexoPack::Facts.collect(dir, files)
        findings = facts["syntax_errors"].map do |error|
          finding("syntax", "high", error["path"], "Ruby syntax error: #{error["message"]}", line: error["line"])
        end
        return findings unless manifest.loaded?

        findings + tool_findings(facts, manifest) + host_findings(facts, manifest) + memory_findings(facts, manifest) + output_findings(facts, manifest) + builtin_findings(facts)
      end

      def memory_findings(facts, manifest)
        return [] if manifest.memory?

        calls = facts["memory_calls"].map do |call|
          finding("undeclared_memory", "high", call["path"], "Colmena.memory is called but capabilities.memory is not true in nexo.yml", line: call["line"])
        end
        tools = builtin_uses(facts).map do |declaration, tool|
          finding("undeclared_memory", "high", declaration["path"], "#{tool} is Colmena's memory tool, but capabilities.memory is not true in nexo.yml",
            line: declaration["line"], tool:, reason: "tool")
        end
        calls + tools
      end

      # Colmena's memory tools keep their names and capabilities: a built-in declared with another
      # capability (or none, so ungated) and a package tool that takes a built-in's name are high,
      # since the Inbox and the gate tell a memory write by its name.
      def builtin_findings(facts)
        builtin = NexoPack::Manifest::BUILTIN_TOOLS
        miscast = builtin_uses(facts).filter_map do |declaration, tool|
          expected = builtin[tool]
          next if declaration["capability"] == expected

          finding("builtin_tool_capability", "high", declaration["path"], "#{tool} is Colmena's memory tool and must be declared with capability: :#{expected}",
            line: declaration["line"], tool:, reason: expected)
        end
        reserved = facts["tool_classes"].select { builtin.key?(it["tool"]) }.map do |tool_class|
          finding("reserved_tool_name", "high", tool_class["path"], "#{tool_class["name"]} takes the name #{tool_class["tool"]}, which Colmena reserves for its memory tool",
            line: tool_class["line"], tool: tool_class["tool"])
        end
        miscast + reserved
      end

      # [declaration, built-in tool name] for every built-in a `tools` call names.
      def builtin_uses(facts) = facts["tools"].flat_map { |declaration| declaration["builtins"].map { [declaration, it] } }

      def output_findings(facts, manifest)
        return [] if manifest.outputs?

        facts["output_calls"].map do |call|
          finding("undeclared_outputs", "high", call["path"], "Colmena.output is called but capabilities.outputs is not true in nexo.yml", line: call["line"])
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
        # colmena-runtime defines the built-ins: one listed under its own capability is in use
        # when a `tools` call names it.
        builtins = builtin_uses(facts).map(&:last)
        unused = NexoPack::Manifest::TOOL_CAPABILITIES.flat_map do |capability|
          in_use = defined + builtins.select { NexoPack::Manifest::BUILTIN_TOOLS[it] == capability }
          (manifest.capability(capability) - in_use).map do |tool|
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
