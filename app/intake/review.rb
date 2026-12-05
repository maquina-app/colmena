# frozen_string_literal: true

module Intake
  # The compare step and the verdict. S6: one finding per addition since the active version (a new
  # [capability, tool] pair is at least medium). The verdict: anything blocking rejects; a
  # warning or a pending runtime needs review; otherwise ready.
  class Review
    ADDITIONS = {
      added_capabilities: ["new_capability", "medium"],
      added_mcp: ["new_mcp_server", "medium"],
      added_mcp_tools: ["new_mcp_tool", "low"],
      added_hosts: ["new_host", "info"],
      added_secrets: ["new_secret", "info"]
    }.freeze

    # The S6 findings for version against active (none for a first version).
    def self.changes(version, active)
      return [] if active.nil? || active == version

      diff = version.diff_against(active)
      ADDITIONS.flat_map do |field, (category, severity)|
        diff.public_send(field).map do |item|
          data = data_for(field, item).merge("from" => active.version)
          {"stage" => "s6", "category" => category, "severity" => severity, "path" => "nexo.yml",
           "message" => "#{category.tr("_", " ")} since #{active.version}: #{Array(item).join(" ")}", "data" => data}
        end
      end
    end

    def self.data_for(field, item)
      case field
      when :added_capabilities then {"capability" => item[0], "tool" => item[1], "key" => "capabilities.#{item[0]}"}
      when :added_mcp then {"mcp" => item, "key" => "mcp"}
      when :added_mcp_tools then {"mcp" => item[0], "tool" => item[1], "key" => "mcp.#{item[0]}.allow"}
      when :added_hosts then {"host" => item, "key" => "capabilities.fetch"}
      else {"secret" => item, "key" => "secrets"}
      end
    end

    def self.verdict(findings)
      if findings.any? { Finding::BLOCKING.include?(it.severity) } then "rejected"
      elsif findings.any? { Finding::WARNING.include?(it.severity) || it.category == "pending_runtime" } then "needs_review"
      else "ready"
      end
    end
  end
end
