# frozen_string_literal: true

module Intake
  # The compare step and the verdict. S6: one finding per addition since the active version (a new
  # [capability, tool] pair is at least medium), and a note per unknown personal data kind. The verdict: anything blocking rejects; a
  # warning needs review; otherwise ready.
  class Review
    ADDITIONS = {
      added_capabilities: ["new_capability", "medium"],
      added_mcp: ["new_mcp_server", "medium"],
      added_mcp_tools: ["new_mcp_tool", "low"],
      added_hosts: ["new_host", "info"],
      added_secrets: ["new_secret", "info"],
      added_memory: ["new_capability", "medium"],
      added_outputs: ["new_capability", "medium"]
    }.freeze

    # Capabilities a webhook (untrusted) run uses without asking a person: the worker's
    # Colmena::Worker::Hooks::UntrustedPermissions::ALLOW. Their finding says so instead of
    # "will ask a person" (reason "read").
    UNASKED_WHEN_UNTRUSTED = %w[read glob].freeze

    # The yes/no capabilities a diff reports as [true], by name.
    CAPABILITY_FLAGS = {added_memory: "memory", added_outputs: "outputs"}.freeze
    # Fields an unknown_pii_kind note names before it only counts them.
    UNKNOWN_PII_SHOWN = 20

    # The S6 findings for version against active (none for a first version).
    def self.changes(version, active)
      return [] if active.nil? || active == version

      diff = version.diff_against(active)
      ADDITIONS.flat_map do |field, (category, severity)|
        diff.public_send(field).map do |item|
          data = data_for(field, item).merge("from" => active.version)
          {"stage" => "s6", "category" => category, "severity" => severity, "path" => "nexo.yml",
           "message" => "#{category.tr("_", " ")} since #{active.version}: #{CAPABILITY_FLAGS[field] || Array(item).join(" ")}", "data" => data}
        end
      end
    end

    # One note for the input fields marked "x-colmena-pii" with a kind Colmena doesn't know: they
    # aren't redacted (PackageVersion::PersonalData). Several name the first UNKNOWN_PII_SHOWN
    # fields and the total, so a schema can't flood the review. For every version, first or not.
    def self.personal_data(version)
      unknown = version.personal_data.unknown
      return [] if unknown.empty?

      note = {"stage" => "s6", "category" => "unknown_pii_kind", "severity" => "info", "path" => version.input_schema_name}
      kinds = unknown.map { it.kind[0, 40] }.uniq
      if unknown.one?
        field = unknown.first
        [note.merge("message" => "#{field.label}: unknown x-colmena-pii kind #{kinds.first}, not redacted",
          "data" => {"name" => field.label, "detail" => kinds.first, "key" => field.label})]
      else
        names = unknown.first(UNKNOWN_PII_SHOWN).map(&:label)
        names << "…" if unknown.size > UNKNOWN_PII_SHOWN
        [note.merge("message" => "#{unknown.size} input fields with unknown x-colmena-pii kinds, not redacted",
          "data" => {"reason" => "many", "total" => unknown.size, "name" => names.join(", "), "detail" => kinds.first(UNKNOWN_PII_SHOWN).join(", ")})]
      end
    end

    def self.data_for(field, item)
      case field
      when :added_capabilities
        data = {"capability" => item[0], "tool" => item[1], "key" => "capabilities.#{item[0]}"}
        UNASKED_WHEN_UNTRUSTED.include?(item[0]) ? data.merge("reason" => "read") : data
      when :added_mcp then {"mcp" => item, "key" => "mcp"}
      when :added_mcp_tools then {"mcp" => item[0], "tool" => item[1], "key" => "mcp.#{item[0]}.allow"}
      when :added_hosts then {"host" => item, "key" => "capabilities.fetch"}
      when :added_memory, :added_outputs
        flag = CAPABILITY_FLAGS.fetch(field)
        {"capability" => flag, "reason" => flag, "key" => "capabilities.#{flag}"}
      else {"secret" => item, "key" => "secrets"}
      end
    end

    def self.verdict(findings)
      if findings.any? { Finding::BLOCKING.include?(it.severity) } then "rejected"
      elsif findings.any? { Finding::WARNING.include?(it.severity) } then "needs_review"
      else "ready"
      end
    end
  end
end
